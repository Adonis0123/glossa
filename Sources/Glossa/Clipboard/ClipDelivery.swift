import AppKit
import GlossaCapture
import GlossaClipboard
import GlossaCore

// WHY: Names what is missing, so the user knows which file to look for.
struct ClipFilesGone: Error, Equatable {
    let names: [String]
    // WHY: The files are there, but macOS keeps Glossa from reading them.
    var isRefused = false
}

// WHY: Puts clips on the clipboard, and into the app behind.
@MainActor
struct ClipDelivery {
    let history: ClipStore
    let paster: ClipPaster

    // WHY: Nil leaves the clipboard as it was. Pasting some of the chosen clips would look like success and lose the rest.
    func write(_ ids: [Clip.ID], _ style: ClipPasteStyle) async throws(ClipFilesGone) -> Int? {
        var items: [PasteboardItemSnapshot] = [], texts: [String] = []
        let before = paster.changeCount
        for id in ids {
            switch style {
            case .original:
                guard let payload = try await payload(of: id), !payload.isEmpty else { return nil }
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

    // WHY: A file may have moved since it was copied. Its old address would paste nothing, and the app behind would not say why.
    func payload(of id: Clip.ID) async throws(ClipFilesGone) -> [PasteboardItemSnapshot]? {
        guard var items = try? await history.payload(of: id) else { return nil }
        let places = await history.files(of: id), gone = places.filter { $0.pasteable == nil }.map(\.url.lastPathComponent)
        guard gone.isEmpty else { throw ClipFilesGone(names: gone) }
        var addresses: [URL] = [], refused: [String] = []
        for place in places {
            if let url = await ClipFiles.openable(place) { addresses.append(url) } else { refused.append(place.url.lastPathComponent) }
        }
        guard refused.isEmpty else { throw ClipFilesGone(names: refused, isRefused: true) }
        var rest = addresses[...]
        for item in items.indices {
            for part in items[item].representations.indices where items[item].representations[part].type == NSPasteboard.PasteboardType.fileURL.rawValue {
                // WHY: No place left means the clip was deleted meanwhile. Its old address must not be pasted unchecked.
                guard let url = rest.popFirst() else { return nil }
                items[item].representations[part].data = Data(url.absoluteString.utf8)
            }
        }
        return items
    }
}
