import GlossaCapture
import GlossaClipboard
import GlossaCore

// WHY: Puts clips on the clipboard, and into the app behind.
@MainActor
struct ClipDelivery {
    let history: ClipStore
    let paster: ClipPaster

    // WHY: Nil leaves the clipboard as it was. Pasting some of the chosen clips would look like success and lose the rest.
    func write(_ ids: [Clip.ID], _ style: ClipPasteStyle) async -> Int? {
        var items: [PasteboardItemSnapshot] = [], texts: [String] = []
        let before = paster.changeCount
        for id in ids {
            switch style {
            case .original:
                guard let payload = try? await history.payload(of: id), !payload.isEmpty else { return nil }
                items += payload
            case .plain, .joined:
                guard let text = try? await history.text(of: id) else { return nil }
                texts.append(text)
            }
        }
        // WHY: Reading a large image takes a moment. What the user copied meanwhile is newer than this request.
        guard paster.isUnchanged(since: before) else { return nil }
        return switch style {
        case .original: paster.write(items)
        case .plain: paster.write(texts.joined(separator: "\n"))
        case .joined(let separator): paster.write(texts.joined(separator: separator))
        }
    }
}
