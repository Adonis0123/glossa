import GlossaCore
import SwiftUI

// WHY: A background probe or fallback could send user text or charge for an unintended request.
@MainActor @Observable
final class EngineTrial {
    static let sample = "The meeting starts at 9:30."
    enum Phase: Equatable {
        case idle
        case waiting
        case streaming(first: Int)
        case finished(first: Int, total: Int)
        case failed(PopoverProblem)
    }

    private(set) var phase = Phase.idle
    private(set) var translation = ""
    @ObservationIgnored private(set) var task: Task<Void, Never>?

    var running: Bool {
        switch phase {
        case .waiting, .streaming: true
        default: false
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        phase = .idle
        translation = ""
    }

    func start(_ kind: EngineKind, provider: any EngineProviding, settings: EngineSettings) {
        guard !running else { return }
        translation = ""
        phase = .waiting
        let start = ContinuousClock.now
        let request = TranslationRequest(text: Self.sample, source: TargetLanguageRule.english, target: TargetLanguageRule.chinese)
        task = Task {
            do {
                try Task.checkCancellation()
                let engine = provider.engine(kind, settings: settings)
                guard engine.kind == kind else { throw EngineError.incomplete }
                let translator = Translator(primary: engine, fallback: nil, noFallbackTimeout: .seconds(15))
                var first: Int?
                for try await event in translator.translate(request) {
                    try Task.checkCancellation()
                    guard case let .piece(text) = event else { continue }
                    if first == nil {
                        let elapsed = Self.elapsed(since: start)
                        first = elapsed
                        phase = .streaming(first: elapsed)
                    }
                    // WHY: Keep a bad endpoint from expanding a one-line diagnostic into a document.
                    guard translation.utf8.count + text.utf8.count <= 2048 else { throw EngineError.incomplete }
                    translation += text
                }
                try Task.checkCancellation()
                guard let first else { throw EngineError.incomplete }
                phase = .finished(first: first, total: Self.elapsed(since: start))
            } catch {
                guard !Task.isCancelled else { return }
                translation = ""
                phase = .failed(PopoverProblem(error))
            }
        }
    }

    private static func elapsed(since start: ContinuousClock.Instant) -> Int {
        let elapsed = start.duration(to: .now).components
        return Int(elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000)
    }
}

struct EngineTrialView: View {
    let kind: EngineKind
    let provider: any EngineProviding
    let settings: EngineSettings
    var ready = true
    @ViewState private var trial = EngineTrial()
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        ThemedSection {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(EngineTrial.sample).font(.system(size: Theme.FontSize.base, weight: .medium))
                    status
                        .font(.system(size: Theme.FontSize.sm))
                        .foregroundStyle(Theme.mutedForeground)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(Theme.Motion.reveal(reducedMotion: reducedMotion))
                }
                Spacer(minLength: 0)
                if trial.running {
                    ProgressView().controlSize(.small)
                        .transition(Theme.Motion.reveal(reducedMotion: reducedMotion))
                }
                Button(trial.running ? UIStrings.Popover.cancel : UIStrings.text("Test Translation", "试译")) {
                    if trial.running { trial.stop() }
                    else { trial.start(kind, provider: provider, settings: settings) }
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(!trial.running && !ready)
            }
            if !trial.translation.isEmpty {
                Text(verbatim: trial.translation)
                    .font(.system(size: Theme.FontSize.base))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .onDisappear { trial.stop() }
        .onChange(of: settings) { trial.stop() }
        #if DEBUG
        .task {
            guard PreviewSnapshots.isRendering, provider is StubEngineProvider, kind == .gemini,
                  PreviewSnapshots.activeScene?.hasPrefix("trial") == true else { return }
            trial.start(kind, provider: provider, settings: settings)
        }
        #endif
    }

    @ViewBuilder private var status: some View {
        let name = UIStrings.Engines.name(kind)
        switch trial.phase {
        case .idle:
            if kind == .apple {
                Text(UIStrings.text("Translate this sample into Chinese on your Mac.", "用这句话试试本机英译中。"))
            } else {
                Text(UIStrings.text("Send this sample to \(name) for a Chinese translation. Usage may count toward your quota.",
                                    "只把这句英文发给 \(name) 试译成中文，可能计入用量。"))
            }
        case .waiting:
            Text(UIStrings.text("Waiting for \(name)…", "正在等 \(name) 返回译文…"))
        case .streaming(let first):
            Text(UIStrings.text("First text in \(first) ms · Translating…", "首字 \(first) 毫秒 · 正在翻译…")).monospacedDigit()
        case let .finished(first, total):
            Label(UIStrings.text("First text \(first) ms · Complete \(total) ms", "首字 \(first) 毫秒 · 全文 \(total) 毫秒"),
                  systemImage: "checkmark.circle.fill").foregroundStyle(Theme.successText).monospacedDigit()
        case .failed(let problem):
            Label(problem.message, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.dangerText)
        }
    }
}
