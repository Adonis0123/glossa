#if DEBUG
import AppKit
import GlossaCore

extension PinBoard {
    func preview(_ scene: String) -> NSWindow? {
        guard let image = try? StubImages.sample() else { return nil }
        let size = StubImages.size, center = CGPoint(x: 600, y: 420)
        var content = PinnedItem.Content.image(image), area = size
        switch scene {
        case "pinText": content = .text(LookupSample.passage)
        case "pinColor": content = .color(Theme.Ink.colors[1])
        default: break
        }
        if case .image = content {} else { area = PinArtwork(content).size() }
        let home = CGRect(x: center.x - area.width / 2, y: center.y - area.height / 2, width: area.width, height: area.height)
        var item = PinnedItem(content: content, document: AnnotationDocument(viewport: home), placement: .init(center: center))
        item.placement.isThumbnail = scene == "pinThumbnail"
        item.placement.passesClicksThrough = scene == "pinClickThrough"
        return showPreview(item) { pin in
            switch scene {
            case "pinReading": pin.preview(.reading(isSlow: true))
            case "pinError": pin.preview(.failed(UIStrings.Image.readFailed))
            default: break
            }
        }
    }
}
#endif
