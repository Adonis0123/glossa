import AppKit
import GlossaCanvas
import GlossaCapture
import GlossaCore
import UniformTypeIdentifiers

@MainActor
final class SnipExporter {
    typealias Confirm = @MainActor (_ title: String, _ detail: String, _ succeeded: Bool) -> Void

    private let clipboard: ImageClipboard
    private let pasteboard: NSPasteboard
    private let folder: @MainActor () -> URL
    private let confirm: Confirm

    init(clipboard: ImageClipboard, pasteboard: NSPasteboard, folder: @escaping @MainActor () -> URL, confirm: @escaping Confirm) {
        self.clipboard = clipboard
        self.pasteboard = pasteboard
        self.folder = folder
        self.confirm = confirm
    }

    // WHY: Call before rendering starts, so a slow render cannot replace something the user copied in the meantime.
    func claimClipboard() -> ImageClipboard.Claim { clipboard.claim() }

    @discardableResult
    func copy(_ image: CGImage, claim: ImageClipboard.Claim, scale: Double = 1, isPrivate: Bool = false) -> Task<Void, Never> {
        let size = UIStrings.Image.regionSize(width: image.width, height: image.height), before = pasteboard.changeCount
        defer { if isPrivate { keepOutOfHistory(since: before) } }
        return clipboard.copy(image, claim: claim, scale: scale) { [confirm] result in
            switch result {
            case .copied: confirm(UIStrings.Popover.copied, size, true)
            case .failed: confirm(UIStrings.Popover.copyFailed, size, false)
            case .superseded: break
            }
        }
    }

    // WHY: The message shows and speaks what was copied, and the history would keep it in the open. Private words do neither.
    func copy(_ text: String, isPrivate: Bool = false) {
        let before = pasteboard.changeCount, written = TextClipboard.write(text, to: pasteboard)
        if isPrivate { keepOutOfHistory(since: before) }
        confirm(written ? UIStrings.Popover.copied : UIStrings.Popover.copyFailed, isPrivate ? UIStrings.text("Private item", "私密内容") : text, written)
    }

    private func keepOutOfHistory(since before: Int) {
        if pasteboard.changeCount != before { ClipboardLoan.note(pasteboard.changeCount, on: pasteboard.name) }
    }

    func save(_ image: CGImage, scale: Double = 1) async {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = Self.fileName(at: .now)
        NSApp.activate()
        guard await panel.begin() == .OK, let url = panel.url else { return }
        await write(image, scale: scale, to: url, options: .atomic)
    }

    func quickSave(_ image: CGImage, scale: Double = 1) async {
        let folder = folder(), name = Self.fileName(at: .now)
        await write(image, scale: scale, to: Self.freeURL(for: name, in: folder), options: .withoutOverwriting)
    }

    // WHY: A terminal takes only the words, a chat window often only the picture. Both lie on the clipboard, and each makes sense alone.
    // The picture already has its notes printed below it.
    func copyForAgent(_ image: CGImage, document: AnnotationDocument, claim: ImageClipboard.Claim, scale: Double = 1) async {
        let folder = folder(), name = Self.fileName(at: .now), document = Canvas.legible(document, notesBelow: true)
        var saved: URL?
        // WHY: Another picture can take the free name while this one is being encoded.
        for attempt in 1...3 where saved == nil {
            let url = Self.freeURL(for: name, in: folder)
            do {
                try await Self.write(image, scale: scale, to: url, options: .withoutOverwriting)
                saved = url
            } catch let error as CocoaError where error.code == .fileWriteFileExists && attempt < 3 {
                continue
            } catch {
                Diagnostics.log.error("snip: save for an agent failed: \(String(describing: type(of: error)), privacy: .public)")
                break
            }
        }
        let legend = UIStrings.text("The numbers match the badges in the picture. Positions are percent from its top left.",
                                    "编号对应图里的圆标，位置是从图片左上角算起的百分比。")
        let words = AgentBrief.text(for: document, picture: saved?.path(percentEncoded: false), legend: legend,
                                    page: Captions(document)?.page(below: document.viewport))
        let named = document.nodes.count { document.subject(of: $0) != nil }
        let recognized = named == 0 ? "" : UIStrings.text(" Controls recognized: \(named).", "认出 \(named) 个控件。")
        let detail = saved.map { UIStrings.text("Paste it into your AI chat. Saved as \($0.lastPathComponent).\(recognized)", "粘贴到 AI 对话框即可。\(recognized)图片已存为 \($0.lastPathComponent)") }
            ?? UIStrings.text("The picture could not be saved, so a terminal gets only the notes.", "图片没能保存，终端里只能粘贴出文字。")
        await clipboard.copy(image, text: words.isEmpty ? nil : words, claim: claim, scale: scale) { [confirm] result in
            switch result {
            case .copied: confirm(UIStrings.text("Copied for AI", "已复制，可交给 AI"), detail, saved != nil)
            case .failed: confirm(UIStrings.Popover.copyFailed, saved?.lastPathComponent ?? name, false)
            case .superseded: break
            }
        }.value
    }

    private func write(_ image: CGImage, scale: Double, to url: URL, options: Data.WritingOptions) async {
        do {
            try await Self.write(image, scale: scale, to: url, options: options)
            confirm(UIStrings.text("Saved", "已保存"), url.lastPathComponent, true)
        } catch {
            Diagnostics.log.error("snip: save failed: \(String(describing: type(of: error)), privacy: .public)")
            confirm(UIStrings.Image.saveFailed, url.lastPathComponent, false)
        }
    }

    @concurrent
    nonisolated private static func write(_ image: CGImage, scale: Double, to url: URL, options: Data.WritingOptions) async throws {
        try await ImageClipboard.png(image, scale: scale).write(to: url, options: options)
    }

    // WHY: A fixed format sorts by time and never contains a character a file system rejects.
    nonisolated static func fileName(at date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Keyling " + formatter.string(from: date) + ".png"
    }

    nonisolated static func freeURL(for name: String, in folder: URL) -> URL {
        let first = folder.appending(path: name), base = first.deletingPathExtension().lastPathComponent
        var url = first, number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appending(path: "\(base) \(number).png")
            number += 1
        }
        return url
    }
}
