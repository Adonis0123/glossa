import AppKit
import GlossaCapture
import GlossaCore

struct PasteTarget {
    var appName: String
    var paste: @MainActor (String) async -> WriteResult
}

@MainActor
final class InlineWriter {
    private let controller: TranslationController
    private let shortcuts: CaptureShortcuts
    private let reveal: @MainActor () -> Void
    private let showAgain: @MainActor () -> Void
    private let openEngines: @MainActor () -> Void
    private let toast = WritingToast()
    private var task: Task<Void, Never>?
    private var capture: Task<Void, Never>?
    private var replacement = 0
    // WHY: Memory only, and only the latest one. Glossa keeps no history of what the user wrote.
    private var last: Replacement?
    private var lastDraft: (original: WritingDraft, written: WritingDraft, field: InputField)?

    init(controller: TranslationController, shortcuts: CaptureShortcuts, reveal: @escaping @MainActor () -> Void,
         showAgain: @escaping @MainActor () -> Void, openEngines: @escaping @MainActor () -> Void) {
        self.controller = controller
        self.shortcuts = shortcuts
        self.reveal = reveal
        self.showAgain = showAgain
        self.openEngines = openEngines
    }

    func compose(at point: CGPoint) {
        guard task == nil else { return }
        task = Task {
            defer { task = nil }
            // WHY: Pressing the shortcut inside the input window returns to the same draft and the same field.
            if NSApp.keyWindow is FloatingPanel {
                return controller.enterText(at: point, pastingInto: controller.pasteTarget)
            }
            // WHY: The input window takes the keyboard, so find the field before it opens.
            open(at: point, for: await InputField.focused())
        }
    }

    func replace(at point: CGPoint) { start(at: point, again: false) }

    // WHY: Picking another engine on the toast should show its answer at once, not on the next message.
    private func retranslate(with engine: EngineKind, at point: CGPoint) {
        controller.chooseWritingEngine(engine)
        start(at: point, again: true)
    }

    private func start(at point: CGPoint, again: Bool) {
        guard task == nil, !DraftWriter.isWriting else { return }
        controller.refreshReadyEngines()
        replacement &+= 1
        let current = replacement
        // WHY: The user may switch apps before the task starts. The key was meant for this one.
        let app = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        let task = Task {
            defer { finish(current) }
            // WHY: An open input window holds the keyboard, so the field behind it cannot be read.
            if !again, NSApp.keyWindow is FloatingPanel, let draft = controller.draft {
                return draft.isEmpty ? controller.escape() : controller.translateDraft()
            }
            // WHY: An app that is still building its tree can take two seconds. Show that the key worked.
            let notice = Task {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                toast.show(.working, at: CGRect(origin: point, size: .zero))
            }
            let field = await InputField.focused(waitingFor: app)
            notice.cancel()
            // WHY: The key was meant for the app that was in front. Another app's text must stay as it is.
            guard !Task.isCancelled, NSWorkspace.shared.frontmostApplication?.processIdentifier == app else { return toast.hide() }
            guard let field else { return hint(UIStrings.Writing.unreadable, at: CGRect(origin: point, size: .zero)) }
            await replace(in: field, at: point, again: again)
        }
        self.task = task
        capture = task
        shortcuts.setCapture(task)
    }

    // WHY: A capture or lookup needs Escape and the user's attention. Finishing the replacement later would surprise them.
    func cancelReplacement() {
        guard let capture else { return }
        capture.cancel()
        shortcuts.endCapture(capture)
        self.capture = nil
        task = nil
    }

    private func finish(_ finished: Int) {
        guard finished == replacement, let capture else { return }
        shortcuts.endCapture(capture)
        self.capture = nil
        task = nil
    }

    private func open(at point: CGPoint, for field: InputField?) {
        guard let field, field.acceptsPaste else { return controller.enterText(at: point) }
        controller.enterText(at: point, pastingInto: PasteTarget(appName: field.appName) { [reveal, showAgain] text in
            let result = await FieldWriter.paste(text, into: field, reveal: reveal)
            if result == .refused || result == .failed { showAgain() }
            return result
        })
    }

    private func replace(in field: InputField, at point: CGPoint, again: Bool) async {
        let anchor = await field.frame() ?? CGRect(origin: point, size: .zero)
        if let last, let written = await field.locate(last) {
            guard again else { return await restore(last, in: written.field, wholeField: written.wholeField, at: anchor) }
            return await replace(last.original, in: written.field, wholeField: written.wholeField, at: anchor, point: point)
        }
        switch field.route {
        case .ignore: toast.hide()
        // WHY: The user picked an engine for the message on the toast, not for whatever has focus now.
        case .replace where again: toast.hide()
        case .replace(let text, let wholeField):
            await replace(text, in: field, wholeField: wholeField, at: anchor, point: point)
        case .compose where again && lastDraft?.field.isSameElement(as: field) != true: toast.hide()
        case .compose:
            guard field.facts.isTerminal || field.facts.isWholeMessage, let draft = await DraftWriter.read(field) else {
                return explain(field, at: anchor)
            }
            await replace(draft, in: field, at: anchor, point: point, again: again)
        }
    }

    private func replace(_ text: String, in field: InputField, wholeField: Bool, at anchor: CGRect, point: CGPoint) async {
        await translate(WritingDraft(pieces: [.text(text)]), at: anchor, point: point) { translations in
            let result = await FieldWriter.replace(translations[0], in: field, wholeField: wholeField)
            if result == .written || result == .sent {
                last = Replacement(text, with: translations[0], in: field)
                lastDraft = nil
            }
            return result
        }
    }

    private func replace(_ draft: WritingDraft, in field: InputField, at anchor: CGRect, point: CGPoint, again: Bool) async {
        var original = draft
        if let lastDraft, lastDraft.field.isSameElement(as: field), draft.isSame(as: lastDraft.written), draft.pieces.count == lastDraft.original.pieces.count {
            guard again else {
                let result = await DraftWriter.rewrite(draft, as: lastDraft.original, in: field)
                return finishRestoring(result, original: lastDraft.original.text, at: anchor)
            }
            original = lastDraft.original
        } else if again {
            return toast.hide()
        }
        guard !original.chinese.isEmpty else { return hint(UIStrings.Writing.noChinese, at: anchor) }
        await translate(original, at: anchor, point: point) { translations in
            let written = original.replacingChinese(with: translations)
            // WHY: Two engines may agree. There is nothing to paste then.
            let result = written.isSame(as: draft) ? .written : await DraftWriter.rewrite(draft, as: written, in: field)
            if result == .written || result == .sent {
                lastDraft = (original, written, field)
                last = nil
            }
            return result
        }
    }

    private func explain(_ field: InputField, at anchor: CGRect) {
        let obstacle = InputField.obstacle(field.facts)
        Diagnostics.log.notice("replace: \(String(describing: obstacle), privacy: .public), terminal \(field.facts.isTerminal, privacy: .public)")
        switch obstacle {
        case .unreadable: hint(UIStrings.Writing.unreadable, at: anchor)
        case .noChinese: hint(UIStrings.Writing.noChinese, at: anchor)
        case .needsSelection: hint(UIStrings.Writing.needsSelection, at: anchor)
        }
    }

    private func hint(_ message: String, at anchor: CGRect) { toast.show(.hint(message), at: anchor) }

    private func restore(_ last: Replacement, in field: InputField, wholeField: Bool, at anchor: CGRect) async {
        finishRestoring(await FieldWriter.replace(last.original, in: field, wholeField: wholeField), original: last.original, at: anchor)
    }

    private func finishRestoring(_ result: WriteResult, original: String, at anchor: CGRect) {
        Diagnostics.log.notice("restore: \(String(describing: result), privacy: .public)")
        switch result {
        case .written, .sent:
            last = nil
            lastDraft = nil
            toast.show(.restored, at: anchor)
        case .refused, .failed:
            guard !Task.isCancelled || result == .failed else { return toast.hide() }
            toast.show(.kept(UIStrings.Writing.notRestored, copy: .original(original)), at: anchor)
        }
    }

    private func translate(_ draft: WritingDraft, at anchor: CGRect, point: CGPoint, write: ([String]) async -> WriteResult) async {
        let engine = controller.writingEngine, started = ContinuousClock.now
        toast.show(.working, at: anchor)
        let originals = draft.chinese, whole = originals.joined(separator: "\n")
        var translations: [String] = [], isNarrowed = false, isAccepted = true
        do {
            if draft.hasMarkers, engine.isAI {
                translations = draft.chinese(in: try await translation(of: draft.marked, with: engine)) ?? []
            }
            if translations.isEmpty {
                for original in originals {
                    guard engine.isAI, !draft.hasMarkers, let (before, block, after) = WritingText.chineseBlock(of: original) else {
                        translations.append(try await translation(of: original, with: engine))
                        continue
                    }
                    let answer = try await translation(of: block, with: engine, within: original).trimmingCharacters(in: .whitespacesAndNewlines)
                    isNarrowed = true
                    isAccepted = isAccepted && WritingText.accepts(answer, forBlock: block, before: before, after: after)
                    translations.append(before + answer + after)
                }
            }
            try Task.checkCancellation()
        } catch {
            guard !Task.isCancelled else { return toast.hide() }
            Diagnostics.log.error("inline translation failed: \(String(describing: type(of: error)), privacy: .public)")
            let problem = PopoverProblem(error)
            guard problem.remedy == .retry else {
                // WHY: The lookup window already knows how to download a language pack or sign in.
                toast.hide()
                return controller.translate(SourceText(text: whole, origin: .selection), at: point, engine: engine)
            }
            return toast.show(.failed(problem.message), at: anchor)
        }
        let english = translations.joined(separator: "\n")
        guard isAccepted, zip(translations, originals).allSatisfy({ WritingText.isComplete($0, of: $1) }) else {
            // WHY: A refused answer between untouched lines reads like a finished message.
            return toast.show(.kept(UIStrings.Writing.changedCode, copy: isNarrowed ? .original(whole) : .translation(english)), at: anchor)
        }
        let translated = ContinuousClock.now
        _ = FieldWriter.takeRefusal()
        let result = await write(translations)
        let step = FieldWriter.takeRefusal() ?? "-"
        Diagnostics.log.notice("replace: \(String(describing: result), privacy: .public) at \(step, privacy: .public), \(english.count, privacy: .public) characters, \(engine.rawValue, privacy: .public) \((translated - started) / .milliseconds(1), privacy: .public) ms, pasting \((ContinuousClock.now - translated) / .milliseconds(1), privacy: .public) ms")
        guard !Task.isCancelled || result != .refused else { return toast.hide() }
        switch result {
        case .written, .sent:
            let choices = controller.model.readyEngines
            toast.show(.replaced(engine, choices: choices.contains(engine) ? choices : [engine] + choices), at: anchor,
                       choose: { [weak self] in self?.retranslate(with: $0, at: point) }, openEngines: openEngines)
        case .refused: toast.show(.kept(UIStrings.Writing.fieldChanged, copy: .translation(english)), at: anchor)
        case .failed: toast.show(.kept(UIStrings.Writing.notTaken, copy: .original(whole)), at: anchor)
        }
    }

    private func translation(of original: String, with engine: EngineKind, within message: String? = nil) async throws -> String {
        var translation = ""
        let request = TranslationRequest(text: original, source: TargetLanguageRule.chinese, target: TargetLanguageRule.english)
        for try await event in controller.makeTranslator(engine, writing: true).translate(request) {
            switch event {
            case .piece(let piece): translation += piece
            case .fellBack: translation = ""
            case .started, .wordAlignment: break
            }
        }
        // WHY: Chat boxes turn added backticks into formatting, which changes what the user wrote.
        return (message ?? original).contains("`") ? translation : translation.replacing("`", with: "")
    }
}
