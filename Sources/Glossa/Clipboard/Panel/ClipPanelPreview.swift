#if DEBUG
import AppKit
import GlossaClipboard
import GlossaCore

@MainActor
enum ClipPanelPreview {
    private static var panel: ClipPanel?
    private static var pill: ClipQueuePill?

    static func window(for scene: String) -> NSWindow? {
        let store = ClipStore(inMemory: scene == "clipsEmpty" ? ClipArchive(categories: SampleClips.categories) : SampleClips.library), status = ClipStatus()
        status.recording = switch scene {
        case "clipsOff": .off
        case "clipsPaused": .paused
        case "clipsDenied": .needsAccess
        default: .on
        }
        if scene == "clipsQueue" {
            let pill = ClipQueuePill(store: store, status: status, skip: {}, stop: {}, isFinished: { false })
            self.pill = pill
            pill.show(1, position: 1, count: 4)
            return pill.window
        }
        var actions = ClipPanelActions()
        actions.unlock = { true }
        actions.turnOn = { [weak status] in status?.recording = .on }
        actions.setPaused = { [weak status] in status?.recording = $0 ? .paused : .on }
        actions.shortcutConflict = { "⌥⌘C: " + ShortcutConflict.possibly("Alfred").message }
        actions.assistant = { ClipAssistant(engine: StubEngine(kind: .chatGPT)) }
        actions.translate = { text in
            AsyncThrowingStream { output in
                output.yield(.started(.chatGPT))
                output.yield(.piece(text == SampleClips.question ? "我可以预订 9:24 去贾斯珀的那班车的靠窗座位吗？" : text))
                output.finish()
            }
        }
        if scene == "clipsNarrow" || PreviewSnapshots.activeCompact { (ClipLayout.shared[.panelWidth], ClipLayout.shared[.panelHeight]) = (ClipLayout.smallestPanel.width, ClipLayout.smallestPanel.height) }
        if scene == "clipsWide" { (ClipLayout.shared[.panelWidth], ClipLayout.shared[.panelHeight], ClipLayout.shared[.panelList]) = (1_240, 760, 380) }
        let panel = ClipPanel(store: store, status: status, actions: actions)
        self.panel = panel
        panel.prepare()
        panel.window?.setContentSize(ClipLayout.shared.panel(fitting: CGSize(width: 1_440, height: 900)))
        Task {
            if scene != "clipsEmpty" { await SampleClips.fillHistory(of: store) }
            panel.model.begin()
            await panel.model.settle()
            await play(scene, panel.model)
            // WHY: A review goes back and forth between the panel and other windows. Unlike the real panel, only Esc and ⌘W put it away, and the preview ends with it.
            if PreviewSnapshots.isLivePreview { panel.hidden = { [weak panel] in panel?.window?.close() } }
        }
        return panel.window
    }

    private static func play(_ scene: String, _ model: ClipPanelModel) async {
        func press(_ commands: ClipPanelCommand...) async {
            for command in commands {
                model.perform(command)
                await model.settle()
            }
        }
        switch scene {
        case "clipsReading", "clipsNarrow", "clipsWide": await press(.category(3), .move(3))
        case "clipsReadingError":
            await press(.category(3), .move(3))
            if let clip = model.current { model.stage(.init(clip: clip, isPrivate: false, text: clip.preview, state: .failed)) }
        case "clipsSearchDeep": model.text = "cider"
        case "clipsPrivateShown": await press(.category(5), .reveal)
        case "clipsSearch": model.text = "bug"
        case "clipsNoMatch": model.text = "zeppelin"
        case "clipsCategory": await press(.category(4))
        case "clipsPrivate": await press(.category(5))
        case "clipsActions": await press(.menu)
        case "clipsSelection": await press(.next, .next, .move(1), .next)
        case "clipsPreview": await press(.move(3))
        case "clipsPreviewZoomed":
            await press(.move(3))
            // WHY: The keys act on the picture once the pane has shown it.
            while model.scale == nil, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
            for _ in 0..<4 { await press(.zoom(.larger)); try? await Task.sleep(for: .milliseconds(40)) }
        case "clipsVideo": await press(.move(1))
        case "clipsSave": await press(.save)
            model.draft?.suggestion = ClipSuggestion(title: UIStrings.text("Ask for a window seat", "订靠窗座位"), category: SampleClips.other.id)
        case "clipsBlanks": await press(.category(3), .accept)
        case "clipsAI", "clipsAIError":
            await press(.category(3), .move(1))
            guard let clip = model.current else { return }
            var answer = ClipPanelModel.Answer(clip: clip, work: .command(.improve), source: clip.preview, engine: .chatGPT)
            if scene == "clipsAI" {
                answer.text = "逐项检查界面的间距、对齐、颜色和文案。\n\n1. 先截下当前界面，列出每处问题和依据。\n2. 每次只改一项，改完在同一场景再截一张。\n3. 把改前和改后的图并排放好，说明改了什么、为什么。\n\n没有改动前截图的，先补拍再开始。"
                answer.state = .done
            } else {
                answer.state = .failed(UIStrings.Errors.rateLimited)
            }
            model.stage(answer)
        case "clipsTranslate": await press(.translate)
        case "clipsDeleted": await press(.move(1), .delete)
        default: break
        }
    }
}

#endif
