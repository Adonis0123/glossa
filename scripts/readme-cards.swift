// Lays real app screenshots over the paper scenes in docs/images/art.
// Usage: swift scripts/readme-cards.swift <screenshot-dir> <output-dir>
// Reads <scene>-<language>.png and writes card-<name>-<language>.jpg.
import AppKit

struct Shot {
    var scene: String
    var x: CGFloat, y: CGFloat, width: CGFloat
    var radius: CGFloat = 0
    // WHY: The panel is slightly see-through, so the window behind it would show as ghost text.
    var isBacked = false
}

struct Card {
    var name: String
    var shots: [Shot]
}

let size = CGSize(width: 1800, height: 1010)
let cards = [
    Card(name: "read", shots: [Shot(scene: "cardHover", x: 720, y: 275, width: 960, radius: 46, isBacked: true)]),
    Card(name: "region", shots: [Shot(scene: "capture", x: 832, y: 266, width: 936, radius: 22)]),
    Card(name: "snip", shots: [Shot(scene: "annotateTicket", x: 820, y: 60, width: 960)]),
    Card(name: "clipboard", shots: [Shot(scene: "clips", x: 710, y: 129, width: 1030, radius: 45, isBacked: true)]),
]

guard CommandLine.arguments.count == 3 else {
    FileHandle.standardError.write(Data("Usage: swift scripts/readme-cards.swift <screenshot-dir> <output-dir>\n".utf8))
    exit(64)
}
let input = URL(fileURLWithPath: CommandLine.arguments[1]), output = URL(fileURLWithPath: CommandLine.arguments[2])
let shade = NSColor(srgbRed: 0.30, green: 0.17, blue: 0, alpha: 1)

func load(_ url: URL) -> CGImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        FileHandle.standardError.write(Data("Cannot read \(url.path). Run scripts/readme-images.sh, which renders it first.\n".utf8))
        exit(1)
    }
    return image
}

// WHY: Layouts are written from the top left, and Core Graphics counts from the bottom left.
func flipped(_ rect: CGRect) -> CGRect { CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height) }

func draw(_ shot: Shot, language: String, in context: CGContext) {
    let image = load(input.appendingPathComponent("\(shot.scene)-\(language).png"))
    let rect = flipped(CGRect(x: shot.x, y: shot.y, width: shot.width, height: shot.width * CGFloat(image.height) / CGFloat(image.width)))
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -14), blur: 44, color: shade.withAlphaComponent(0.5).cgColor)
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    context.addPath(CGPath(roundedRect: rect, cornerWidth: shot.radius, cornerHeight: shot.radius, transform: nil))
    context.clip()
    if shot.isBacked {
        context.setFillColor(.white)
        context.fill(rect)
    }
    context.draw(image, in: rect)
    context.endTransparencyLayer()
    context.restoreGState()
}

for card in cards {
    let art = load(URL(fileURLWithPath: "docs/images/art/\(card.name).jpg"))
    for language in ["en", "zh-CN"] {
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { exit(1) }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        context.interpolationQuality = .high
        let height = size.width * CGFloat(art.height) / CGFloat(art.width)
        context.draw(art, in: flipped(CGRect(x: 0, y: (size.height - height) / 2, width: size.width, height: height)))
        card.shots.forEach { draw($0, language: language, in: context) }
        let url = output.appendingPathComponent("card-\(card.name)-\(language).jpg")
        guard let image = context.makeImage(), let file = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else { exit(1) }
        CGImageDestinationAddImage(file, image, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
        guard CGImageDestinationFinalize(file) else { exit(1) }
        print(url.lastPathComponent)
    }
}
