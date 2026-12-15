import AppKit
import GlossaCore
import SwiftUI
import UniformTypeIdentifiers

/// Window size for an image shown twice side by side: as large as the image needs, at most 90% of the screen.
enum ImageWindowLayout {
    static let screenFraction: CGFloat = 0.9
    /// Toolbar, status line and hint row above and below the panes.
    static let chromeHeight: CGFloat = 182
    /// Padding around and between the two panes.
    static let chromeWidth: CGFloat = 48
    static let minimum = CGSize(width: 760, height: 460)

    /// Enlarge small captures without making a short label occupy the entire screen.
    static func selectionSize(image: CGSize, screen: CGSize) -> CGSize {
        let limit = CGSize(width: max(640, screen.width * screenFraction),
                           height: max(400, screen.height * screenFraction))
        let scale = min(1.6, (limit.width - 32) / max(image.width, 1), (limit.height - 104) / max(image.height, 1))
        return CGSize(width: min(limit.width, max(660, (image.width * scale).rounded() + 32)),
                      height: min(limit.height, max(400, (image.height * scale).rounded() + 104)))
    }

    /// `image` is the image size in points; `screen` the visible frame of the screen the window opens on.
    static func contentSize(image: CGSize, screen: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0 else { return minimum }
        let maxWidth = screen.width * screenFraction, maxHeight = screen.height * screenFraction
        let scale = min(1, (maxWidth - chromeWidth) / (2 * image.width), (maxHeight - chromeHeight) / image.height)
        let width = 2 * image.width * scale + chromeWidth
        let height = image.height * scale + chromeHeight
        return CGSize(
            width: min(max(width, minimum.width), maxWidth),
            height: min(max(height, minimum.height), maxHeight)
        )
    }
}

@MainActor
final class ImageWindowController: NSWindowController, NSWindowDelegate {
    /// The image on show. The app keeps one image window and loads each new image into it.
    private(set) var translation: ImageTranslation
    private let actions: PopoverActions
    /// Called with an image the user pastes (⌘V) into the window; the app loads it like a capture.
    var onPasteImage: ((CGImage) -> Void)?
    var pasteboard = NSPasteboard.general
    var beep: () -> Void = { NSSound.beep() }
    private(set) var imageToolbar: ImageToolbar?
    #if DEBUG
    private var previewTask: Task<Void, Never>?
    #endif

    func captureAgain() {
        actions.openImage(.screen(translation.purpose))
    }

    init(translation: ImageTranslation, actions: PopoverActions) {
        self.translation = translation
        self.actions = actions
        let window = ImageKeyWindow(
            contentRect: NSRect(origin: .zero, size: ImageWindowLayout.minimum),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = UIStrings.Image.windowTitle
        window.titlebarAppearsTransparent = true
        window.backgroundColor = Theme.windowBackground
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 640, height: 400)
        super.init(window: window)
        window.delegate = self
        window.owner = self
        imageToolbar = ImageToolbar(host: self)
        show(translation)
        window.center()
    }

    /// Replaces the window's image, stopping all work on the previous image.
    func load(_ translation: ImageTranslation) {
        self.translation.close()
        self.translation = translation
        imageToolbar?.refresh()
        show(translation)
    }

    private func show(_ translation: ImageTranslation) {
        guard let window else { return }
        translation.purposeChanged = { [weak self] in
            guard let self else { return }
            self.window?.title = self.translation.purpose.title
            self.imageToolbar?.refresh()
            guard let window = self.window, !window.styleMask.contains(.fullScreen), let screen = window.screen else { return }
            let ideal = ImageWindowLayout.contentSize(image: SideBySideImages.pointSize(of: self.translation.image),
                                                     screen: screen.visibleFrame.size)
            if let current = window.contentView?.bounds.size, ideal.width > current.width {
                let size = CGSize(width: ideal.width, height: max(current.height, ideal.height))
                let frame = window.frameRect(forContentRect: .init(origin: .zero, size: size))
                let centered = CGRect(x: window.frame.midX - frame.width / 2, y: window.frame.midY - frame.height / 2,
                                      width: frame.width, height: frame.height)
                window.setFrame(window.constrainFrameRect(centered, to: screen), display: true)
            }
        }
        window.title = translation.purpose.title
        let hosting = NSHostingController(rootView: ImageWindowView(translation: translation, actions: actions))
        // The window, not SwiftUI's ideal size, decides the size, so the user can drag any edge to resize.
        hosting.sizingOptions = []
        window.contentViewController = hosting
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let image = SideBySideImages.pointSize(of: translation.image)
        if translation.selectingText {
            window.setContentSize(ImageWindowLayout.selectionSize(image: image, screen: screen))
        } else {
            window.setContentSize(ImageWindowLayout.contentSize(image: image, screen: screen))
        }
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The Trigger Key while this window is key: translates a left-pane selection, otherwise does nothing.
    func handleTriggerKey() {
        // With focus in the right pane, a selection still showing on the left is not what the user means.
        guard !translatedPaneHasFocus else { return }
        translation.translateSelection()
    }

    var translatedPaneHasFocus: Bool {
        let responder = window?.firstResponder
        let layer = (responder as? SelectableTextView)?.textLayer ?? (responder as? SelectableTextLayer)
        return layer?.pane == .translated
    }

    /// ⌘V: loads the pasted image, or beeps when the pasteboard holds none. Only this window's responder chain reaches it.
    @objc func paste(_ sender: Any?) {
        guard let image = pasteboard.readObjects(forClasses: [NSImage.self])?.first as? NSImage,
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            translation.noImageToPaste()
            beep()
            return
        }
        onPasteImage?(cgImage)
    }

    func windowWillClose(_ notification: Notification) {
        #if DEBUG
        cancelPreviewTasks()
        #endif
        translation.close()
    }

    func saveImage() {
        guard let window, translation.canSave else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = UIStrings.Image.saveFileName
        panel.beginSheetModal(for: window) { [weak self, translation] response in
            guard response == .OK, let url = panel.url, self?.translation === translation else { return }
            Task { [weak self] in
                do {
                    try await translation.save(to: url)
                } catch {
                    Diagnostics.log.error("image: save failed: \(String(describing: type(of: error)), privacy: .public)")
                    guard self?.translation === translation, window.isVisible else { return }
                    let alert = NSAlert()
                    alert.messageText = UIStrings.Image.saveFailed
                    await alert.beginSheetModal(for: window)
                }
            }
        }
    }
}

/// Image commands are local to this window. Text selection, editing and paste stay with AppKit.
private final class ImageKeyWindow: NSWindow {
    weak var owner: ImageWindowController?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let owner, attachedSheet == nil, event.type == .keyDown,
              let key = event.charactersIgnoringModifiers else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let doc = owner.translation
        if let editor = firstResponder as? DraftTextView {
            if event.keyCode == 53, editor.hasMarkedText() { return super.performKeyEquivalent(with: event) }
            if editor.handleTextCommand(event) { return true }
        }
        if flags.isEmpty, event.keyCode == 53, doc.draft == nil {
            if doc.controller.model.isVisible { doc.controller.escape() }
            else if doc.selection != nil { doc.dismissSelection() }
            else { performClose(nil) }
            return true
        }
        if doc.selectingText, doc.phase == .selectable, !doc.controller.model.isVisible,
           (firstResponder as? NSTextView)?.isEditable != true {
            // SwiftUI can leave focus on the window between the two views.
            // A focused control still owns Return, even if a selection remains visible.
            if flags.isEmpty, event.keyCode == 36 || event.keyCode == 76,
               firstResponder === self || firstResponder is ReadOnlyTextView,
               let selection = doc.selection, !selection.text.isEmpty {
                let written = TextClipboard.write(selection.text, to: owner.pasteboard)
                doc.selectionFeedback.record(written)
                if written { performClose(nil) }
                return true
            }
            if flags == .command {
                switch key.lowercased() {
                case "a": doc.selectAllOriginal(); return true
                case "c": doc.selectionFeedback.record(TextClipboard.write(doc.textToCopy, to: owner.pasteboard)); return true
                default: break
                }
            }
        }
        if (firstResponder as? ReadOnlyTextView)?.handleTextCommand(event) == true { return true }
        // A long transcript can scroll the initial row out of SwiftUI's lazy
        // stack. Copy the selection it left behind without intercepting edits.
        if flags == .command, key.lowercased() == "c", doc.viewMode == .text, doc.draft == nil,
           (firstResponder as? NSTextView)?.isEditable != true, let selection = doc.selection {
            doc.selectionFeedback.record(TextClipboard.write(selection.text, to: owner.pasteboard))
            return true
        }
        if flags == [.command, .shift], key.lowercased() == "c", doc.canSave {
            doc.copyImage(.translated)
            return true
        }
        guard flags == .command || (flags == [.command, .shift] && key == "+") else {
            return super.performKeyEquivalent(with: event)
        }
        switch key {
        case "1", "2", "3":
            guard let index = Int(key), doc.availableViews.indices.contains(index - 1) else { return super.performKeyEquivalent(with: event) }
            doc.setViewMode(doc.availableViews[index - 1])
            owner.imageToolbar?.refresh()
        case "0" where doc.viewMode != .text: doc.zoom(.fit)
        case "-" where doc.viewMode != .text: doc.zoom(.smaller)
        case "=", "+":
            guard doc.viewMode != .text else { return super.performKeyEquivalent(with: event) }
            doc.zoom(.larger)
        case "s" where doc.canSave: owner.saveImage()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}

#if DEBUG
extension ImageWindowController {
    func cancelPreviewTasks() {
        previewTask?.cancel()
        previewTask = nil
    }

    /// Exercise the same pixel hit-test as a click. Preview output never uses the system clipboard.
    func previewWord(copy: Bool) {
        func layer(in view: NSView) -> SelectableTextLayer? {
            if let layer = view as? SelectableTextLayer, layer.pane == .original { return layer }
            for child in view.subviews {
                if let found = layer(in: child) { return found }
            }
            return nil
        }
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            guard let self, let content = window?.contentView else { return }
            translation.startIfNeeded()
            await translation.task?.value
            guard !Task.isCancelled else { return }
            let words = TextPiece.lines(of: translation.blocks)
            for piece in words {
                guard let word = piece.words.first(where: {
                    (piece.text as NSString).substring(with: $0.range) == SampleTicket.reference
                }) else { continue }
                for _ in 0..<30 {
                    guard !Task.isCancelled else { return }
                    if let layer = layer(in: content),
                       layer.selectWord(at: CGPoint(x: word.box.midX, y: word.box.midY)) {
                        if copy {
                            translation.selectionFeedback.record(TextClipboard.write(translation.textToCopy, to: pasteboard))
                        }
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
        }
    }
}
#endif
