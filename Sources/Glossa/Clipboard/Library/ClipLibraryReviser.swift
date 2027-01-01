import GlossaCore
import Observation
import SwiftUI

// WHY: The answer is a proposal. The owner's text stays as it is until they take it, and it can be brought back afterwards.
@MainActor
@Observable
final class ClipLibraryReviser {
    enum State: Equatable { case asking, running, done, replaced, failed(String) }

    var wish = ""
    private(set) var draft: ClipLibraryDraft?
    private(set) var state = State.asking
    private(set) var text = ""
    private(set) var engine: EngineKind?
    private var previous = ""
    private var command: ClipCommand?
    @ObservationIgnored private var task: Task<Void, Never>?
    private let store: any ClipStoring
    private let assistant: () -> ClipAssistant?

    init(store: any ClipStoring, assistant: @escaping () -> ClipAssistant?) {
        self.store = store
        self.assistant = assistant
    }

    // WHY: Words typed after the replacement would be lost with it.
    var canUndo: Bool { state == .replaced && draft?.text == text }

    // WHY: False when no AI engine is ready.
    func open(_ draft: ClipLibraryDraft) -> Bool {
        close()
        guard let engine = assistant()?.engine.kind else { return false }
        (self.draft, self.engine) = (draft, engine)
        return true
    }

    func close() {
        task?.cancel()
        (draft, state, text, previous, command, wish) = (nil, .asking, "", "", nil, "")
    }

    func askAgain() {
        task?.cancel()
        (state, text) = (.asking, "")
    }

    func send() {
        let wish = wish.trimmingCharacters(in: .whitespacesAndNewlines)
        if !wish.isEmpty { run(.custom(wish)) }
    }

    func retry() { if let command { run(command) } }

    func run(_ command: ClipCommand) {
        guard let draft, let assistant = assistant() else { return }
        task?.cancel()
        (self.command, state, text, engine) = (command, .running, "", assistant.engine.kind)
        let source = draft.text
        task = Task { [weak self, store] in
            // WHY: Asked now, not when the page was drawn. A category may have become private since.
            let isOpen = await store.categories().first { $0.id == draft.category }?.isPrivate == false
            guard !Task.isCancelled else { return }
            guard isOpen else { self?.close(); return }
            do {
                for try await piece in assistant.run(command, on: source) {
                    try Task.checkCancellation()
                    self?.text += piece
                }
                try Task.checkCancellation()
                guard self?.text.isEmpty == false else { throw EngineError.incomplete }
                self?.state = .done
            } catch {
                if !Task.isCancelled { self?.state = .failed(PopoverProblem.answer(error)) }
            }
        }
    }

    func replace(_ type: (String, ClipLibraryDraft) -> Void) {
        guard state == .done, let draft else { return }
        previous = draft.text
        type(text, draft)
        state = .replaced
    }

    func undo(_ type: (String, ClipLibraryDraft) -> Void) {
        guard canUndo, let draft else { return }
        type(previous, draft)
        close()
    }
}

extension PopoverProblem {
    static func answer(_ error: any Error) -> String {
        error as? EngineError == .incomplete ? UIStrings.text("The engine returned no text.", "引擎没有返回文字。") : PopoverProblem(error).message
    }
}

struct ClipLibraryRevision: View {
    let model: ClipLibraryModel
    @Bindable var reviser: ClipLibraryReviser
    let draft: ClipLibraryDraft
    var focus: FocusState<ClipLibraryModel.Focus?>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").foregroundStyle(Theme.accentForeground).accessibilityHidden(true)
                Text(UIStrings.text("Edit with AI", "AI 修改")).fontWeight(.semibold)
                if let engine = reviser.engine { Text(UIStrings.Engines.name(engine)).foregroundStyle(Theme.mutedForeground) }
                Spacer(minLength: 4)
                if reviser.state == .running { ProgressView().controlSize(.small) }
                IconAction(UIStrings.Popover.close, "xmark", size: 24, action: reviser.close)
            }
            .font(.system(size: Theme.FontSize.sm))
            switch reviser.state {
            case .asking: asking
            case .running: answer
            case .done: answer
            case .replaced: EmptyView()
            case .failed(let reason): Text(reason).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            }
            keys
        }
        .font(.system(size: Theme.FontSize.base))
        .padding(12)
        .background(Theme.background, in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.border) }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private var asking: some View {
        TextField(UIStrings.text("Say what to change, such as: turn it into a checklist", "想怎么改？例如：改写成检查清单"), text: $reviser.wish)
            .textFieldStyle(.roundedBorder)
            .focused(focus, equals: .wish)
            .onSubmit(reviser.send)
    }

    @ViewBuilder private var answer: some View {
        if reviser.text.isEmpty {
            Text(UIStrings.text("Writing…", "正在生成…")).foregroundStyle(Theme.mutedForeground)
        } else {
            ScrollView {
                Text(reviser.text).font(.system(size: Theme.FontSize.md)).lineSpacing(3).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: 150)
        }
    }

    private var keys: some View {
        HStack(spacing: 8) {
            switch reviser.state {
            case .asking:
                Button(UIStrings.text("Improve prompt", "优化提示词")) { reviser.run(.improve) }.buttonStyle(SecondaryButtonStyle())
                Button(UIStrings.text("Shorten", "精简")) { reviser.run(.shorten) }.buttonStyle(SecondaryButtonStyle())
                Spacer(minLength: 0)
                Button(UIStrings.text("Send", "发送"), action: reviser.send).buttonStyle(PrimaryButtonStyle())
                    .disabled(reviser.wish.allSatisfy(\.isWhitespace))
            case .running:
                Spacer(minLength: 0)
                Button(UIStrings.text("Stop", "停止"), action: reviser.askAgain).buttonStyle(SecondaryButtonStyle())
            case .done:
                Spacer(minLength: 0)
                Button(UIStrings.text("Ask again", "重新提要求"), action: reviser.askAgain).buttonStyle(SecondaryButtonStyle())
                Button(UIStrings.text("Replace", "替换原文")) { reviser.replace(type) }.buttonStyle(PrimaryButtonStyle())
            case .replaced:
                Text(UIStrings.text("Replaced", "已替换")).foregroundStyle(Theme.successText)
                Spacer(minLength: 0)
                if reviser.canUndo { Button(UIStrings.text("Undo", "撤销")) { reviser.undo(type) }.buttonStyle(SecondaryButtonStyle()) }
            case .failed:
                Spacer(minLength: 0)
                Button(UIStrings.text("Ask again", "重新提要求"), action: reviser.askAgain).buttonStyle(SecondaryButtonStyle())
                Button(UIStrings.Popover.retry, action: reviser.retry).buttonStyle(PrimaryButtonStyle())
            }
        }
    }

    private func type(_ text: String, _ draft: ClipLibraryDraft) { model.type(text, composing: false, in: draft) }
}
