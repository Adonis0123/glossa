import CoreGraphics
import Foundation
import Testing
@testable import GlossaCore

private func picture(_ width: Int, _ height: Int, _ color: CGColor = CGColor(gray: 1, alpha: 1), space: CFString = CGColorSpace.sRGB) throws -> CGImage {
    let context = try #require(CGContext.bitmap(width: width, height: height, space: CGColorSpace(name: space)))
    context.setFillColor(color)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try #require(context.makeImage())
}

private func desktop() throws -> CaptureFrame {
    try #require(CaptureFrame(displays: [
        ScreenSnapshot(displayID: 1, frame: CGRect(x: 0, y: 0, width: 100, height: 50), image: picture(200, 100)),
        ScreenSnapshot(displayID: 2, frame: CGRect(x: 100, y: 0, width: 100, height: 50), image: picture(100, 50, space: CGColorSpace.displayP3)),
    ]))
}

private func decode(_ json: String) throws -> HotkeyMap { try JSONDecoder().decode(HotkeyMap.self, from: Data(json.utf8)) }

// WHY: What version 0.9 saves and reads. A rollback must still find every shortcut it knows.
private struct ShippedKeys: Codable, Equatable {
    var primary: KeyChord? = .f5, image: KeyChord? = .f6, input: KeyChord? = .shiftF5, replace: KeyChord? = .f8
    var reopen: KeyChord? = .f7, selectText: KeyChord? = .shiftF6, anywhere: KeyChord?
}

struct SnipCoreTests {
    @Test func historyStaysInsideBothLimitsAndStopsAtItsEnds() throws {
        var ring = CaptureHistoryRing()
        for _ in 0..<12 { ring.record(.init(frame: try desktop(), document: .init(viewport: .zero))) }
        let ids = ring.entries.map(\.id)
        #expect(ids.count == 10)
        #expect(ring.entry(.older, from: nil)?.id == ids.last && ring.entry(.newer, from: nil) == nil)
        #expect(ring.entry(.older, from: ids[0]) == nil && ring.entry(.newer, from: ids[0])?.id == ids[1])
        var small = CaptureHistoryRing(maxBytes: ring.entries[0].frame.byteCount * 2)
        for entry in ring.entries { small.record(entry) }
        #expect(small.entries.map(\.id) == Array(ids.suffix(2)))
        let shared = ring.entries[9].frame, first = UUID(), second = UUID()
        for id in [first, second, first] {
            small.record(.init(id: id, frame: shared, document: .init(viewport: shared.desktop)))
        }
        #expect(small.entries.map(\.id) == [ids[8], shared.id, second, first] && small.byteCount == small.maxBytes)
        #expect(small.entry(.older, from: first)?.id == second && small.entry(.newer, from: second)?.id == first)
        small.record(ring.entries[0])
        #expect(small.entries.map(\.id) == [shared.id, second, first, ids[0]])
        var tiny = CaptureHistoryRing(maxBytes: 1)
        for entry in ring.entries { tiny.record(entry) }
        #expect(tiny.entries.map(\.id) == [ids[9]])
        tiny.limit(to: 0)
        tiny.record(ring.entries[0])
        #expect(tiny.entries.isEmpty)
    }

    @Test func frontWindowWinsUntilASmallerElementArrives() {
        var index = RegionIndex(windows: [.init(kind: .window, frame: CGRect(x: 10, y: 10, width: 100, height: 100), windowID: 7),
                                          .init(kind: .window, frame: CGRect(x: 0, y: 0, width: 500, height: 500), windowID: 8)],
                                displays: [.init(kind: .display, frame: CGRect(x: 0, y: 0, width: 1512, height: 982))])
        let point = CGPoint(x: 20, y: 20)
        #expect(index.candidates(at: point).map(\.windowID) == [7, nil])
        let button = DetectedRegion(kind: .element, frame: CGRect(x: 15, y: 15, width: 20, height: 20))
        for _ in 0..<2 { index.add([button, button], in: 7) }
        #expect(index.candidates(at: point).map(\.kind) == [.element, .window, .display])
    }

    @Test func newShortcutsFillInOnlyWhenTheirKeyIsFree() throws {
        let legacy = try decode(#"{"primary":{"keyCode":96,"modifiers":0},"image":{"keyCode":97,"modifiers":0},"replace":{"keyCode":122,"modifiers":0}}"#)
        #expect(legacy[.replace] == .f1 && legacy[.snip] == nil)
        #expect(legacy[.pin] == .f3 && legacy[.togglePins] == .shiftF3 && legacy[.clickThrough] == nil)
        #expect(try decode(#"{"primary":null,"anywhere":null,"image":null}"#).isEmpty)
        #expect(try JSONDecoder().decode(HotkeyMap.self, from: JSONEncoder().encode(ShippedKeys())) == HotkeyMap())
        #expect(try JSONDecoder().decode(ShippedKeys.self, from: JSONEncoder().encode(HotkeyMap())) == ShippedKeys(primary: .f4, input: .shiftF4))
        var off = HotkeyMap()
        (off[.snip], off[.primary]) = (nil, .f5)
        #expect(try JSONDecoder().decode(HotkeyMap.self, from: JSONEncoder().encode(off)) == off)
    }

    // WHY: Windows reads the same vectors. Without this, the two upgrades could drift apart unnoticed.
    @Test func upgradesMatchTheSharedVectors() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appending(path: "shared/conformance/trigger-migration.json")))
        let vectors = try #require((file as? [String: Any])?["vectors"] as? [[String: Any]])
        let codes: [String: UInt16] = ["F4": 0x76, "F5": 0x60, "F6": 0x61, "F7": 0x62, "T": 0x11]
        func chord(_ value: Any) throws -> KeyChord? {
            guard let parts = (value as? String)?.split(separator: "+").map(String.init) else { return nil }
            var modifiers: KeyChord.Modifiers = []
            if parts.contains("Shift") { modifiers.insert(.shift) }
            if parts.contains("Alt") { modifiers.insert(.option) }
            return KeyChord(keyCode: try #require(codes[parts[parts.count - 1]]), modifiers: modifiers)
        }
        #expect(vectors.count >= 11)
        for vector in vectors {
            let legacy = try #require(vector["legacyJson"] as? [String: Any]), expected = try #require(vector["expected"] as? [String: Any])
            let saved = try legacy.mapValues { try chord($0).map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) } ?? NSNull() }
            let upgraded = try JSONDecoder().decode(HotkeyMap.self, from: JSONSerialization.data(withJSONObject: saved))
            for (key, value) in expected {
                let action = try #require(HotkeyAction(rawValue: key)), wanted = try chord(value)
                #expect(upgraded[action] == wanted, "\(vector["id"] ?? "") \(key)")
            }
        }
    }

    @Test func recroppingMovesNoInkAndUndoCoversBoth() {
        let style = AnnotationStyle(color: .init(red: 1, green: 0, blue: 0), lineWidth: 3)
        var document = AnnotationDocument(viewport: CGRect(x: 100, y: 100, width: 400, height: 300))
        var history = EditHistory(document)
        document.nodes.append(.init(shape: .counter(document.nextCounter, center: CGPoint(x: 150, y: 150)), style: style))
        history.commit(document)
        document.viewport = document.viewport.insetBy(dx: 20, dy: 20)
        history.commit(document)
        history.commit(document)
        #expect(history.current.nodes == document.nodes && document.nextCounter == 2)
        history.undo()
        #expect(history.current.viewport.minX == 100 && history.current.nodes.count == 1)
        history.undo()
        #expect(history.current.nodes.isEmpty && history.canRedo && !history.canUndo)
        history.redo()
        #expect(history.current.nodes.count == 1)
    }

    @Test func zoomingBackAroundThePointerRestoresThePin() async throws {
        let start = PinnedItem.Placement(center: CGPoint(x: 100, y: 100)), pointer = CGPoint(x: 50, y: 50)
        var placement = start
        placement.zoom(by: 2, around: pointer)
        #expect(placement.center == CGPoint(x: 150, y: 150))
        placement.zoom(by: 0.5, around: pointer)
        #expect(placement == start)
        placement.zoom(by: 100, around: pointer)
        #expect(placement.zoom == 8)
        let pin = PinnedItem(content: .image(try picture(2, 2)), document: .init(viewport: .zero), placement: start)
        #expect(await Task.detached { pin.placement }.value == start)
    }

    // WHY: On a wide-gamut display the same pixel has two readings. Equal numbers would mean a conversion was skipped.
    @Test func cropsKeepTheirColourSpaceAndSamplesReadBothSpaces() async throws {
        let displayP3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let green = try #require(CGColor(colorSpace: displayP3, components: [0.2, 0.8, 0.4, 0.5]))
        let wide = ScreenSnapshot(displayID: 1, frame: CGRect(x: 0, y: 0, width: 20, height: 20), image: try picture(20, 20, green, space: CGColorSpace.displayP3))
        let crop = try #require(await ScreenCrop(CGRect(x: 2, y: 2, width: 9, height: 9), on: [wide])?.image())
        #expect(crop.colorSpace?.name == CGColorSpace.displayP3)
        let sample = try #require(PixelSample(crop, x: 3, y: 3))
        #expect(abs(sample.displayP3.red - 0.2) < 0.01 && abs(sample.displayP3.green - 0.8) < 0.01 && abs(sample.displayP3.alpha - 0.5) < 0.01)
        #expect(sample.sRGB.red < 0.05 && sample.sRGB.hexText != sample.displayP3.hexText)
        #expect(PixelSample(crop, x: 9, y: 0) == nil)
        let both = try #require(await ScreenCrop(CGRect(x: 90, y: 0, width: 20, height: 20), on: desktop().displays)?.image())
        #expect(both.colorSpace?.name == CGColorSpace.displayP3 && both.width == 40)
    }
}

@Suite struct ColorTextTests {
    @Test func everyCopiedColorPinsAsTheSameColor() throws {
        let context = try #require(CGContext.bitmap(width: 2, height: 2, space: CGColorSpace(name: CGColorSpace.sRGB)))
        context.setFillColor(CGColor(srgbRed: 234 / 255, green: 198 / 255, blue: 72 / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        let image = try #require(context.makeImage()), sample = try #require(PixelSample(image, x: 1, y: 1))
        #expect(ColorFormat.available(displayP3: false).map { $0.text(sample) } == ["234, 198, 72", "#EAC648"])
        #expect(ColorFormat.displayP3.text(sample).hasPrefix("color(display-p3 0."))
        for format in ColorFormat.allCases {
            let copied = format.text(sample), color = try #require(ColorText.parse(copied), "\(copied)")
            #expect(color.bytes == (234, 198, 72), "\(copied)")
        }
        #expect(ColorFormat.rgb.next(displayP3: false) == .hex && ColorFormat.hex.next(displayP3: false) == .rgb)
        #expect(ColorFormat.hex.next(displayP3: true) == .displayP3 && ColorFormat.displayP3.next(displayP3: false) == .rgb)
        #expect(PixelSample(image, x: 2, y: 0) == nil && PixelSample.nearest(in: image, x: 2, y: -3) == sample)
    }

    @Test func onlyAWholeColorIsRead() {
        let colors = ["234, 198, 72": "#EAC648", " 0.5,1.0, 0 ": "#80FF00", "1, 1, 0": "#010100", "eac648": "#EAC648", "#FFF": "#FFFFFF",
                      "rgb(62 99 221)": "#3E63DD", "rgba(62,99,221,.5)": "#3E63DD", "color(display-p3 1 1 1)": "#FFFFFF"]
        for (text, hex) in colors { #expect(ColorText.parse(text)?.hexText == hex, "\(text)") }
        for text in ["256, 0, 0", "1.5, 0, 0", "1 2 3", "1, 2", "1, 2, 3, 4", "-1, 0, 0", "bad", "face", "nan, 0, 0", "Use #3E63DD", "color(display-p3 2 0 0)", ""] {
            #expect(ColorText.parse(text) == nil, "\(text)")
        }
    }

    @Test func theFarEdgeOfADisplayIsItsLastPixel() throws {
        let context = try #require(CGContext.bitmap(width: 200, height: 100, space: nil)), image = try #require(context.makeImage())
        let display = ScreenSnapshot(displayID: 1, frame: CGRect(x: -100, y: 20, width: 100, height: 50), image: image)
        for (point, x, y) in [(CGPoint(x: 0, y: 70), 199, 99), (CGPoint(x: -100, y: 20), 0, 0), (CGPoint(x: 900, y: -900), 199, 0),
                              (CGPoint(x: -0.6, y: 69.4), 198, 98), (CGPoint(x: CGFloat.nan, y: 45), 0, 50)] {
            #expect(display.pixel(at: point) == (x, y), "\(point)")
        }
    }
}

@Suite struct TextSelectionMapTests {
    private static let size = CGSize(width: 400, height: 200)

    private static func map(_ lines: [RecognizedLine], size: CGSize = size) -> TextSelectionMap {
        TextSelectionMap(lines, size: size) { $0.map { _ in 1 } }
    }

    private static func each(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat = 20) -> RecognizedLine {
        let count = text.count
        return RecognizedLine(text: text, box: CGRect(x: x, y: y, width: width * CGFloat(count), height: 20), segments: (0..<count).map {
            .init(range: $0..<($0 + 1), box: CGRect(x: x + CGFloat($0) * width, y: y, width: width, height: 20))
        })
    }

    // WHY: Vision's real answer: one box for every letter of a Latin word, and an empty box for the space.
    private static let mixed = RecognizedLine(text: "截图 cafe\u{301}👨‍👩‍👧", box: CGRect(x: 10, y: 10, width: 150, height: 20), segments: [
        .init(range: 0..<1, box: CGRect(x: 10, y: 10, width: 20, height: 20)), .init(range: 1..<2, box: CGRect(x: 30, y: 10, width: 20, height: 20)),
        .init(range: 2..<3, box: .zero),
    ] + (3..<7).map { .init(range: $0..<($0 + 1), box: CGRect(x: 60, y: 10, width: 80, height: 20)) } + [.init(range: 7..<8, box: CGRect(x: 140, y: 10, width: 20, height: 20))])

    @Test func caretsFollowEveryLetterAndNeverSplitACharacter() throws {
        let map = Self.map([Self.mixed])
        func text(_ from: CGFloat, _ to: CGFloat) throws -> String {
            map.text(of: try #require(map.selection(from: CGPoint(x: from, y: 20), to: CGPoint(x: to, y: 20))))
        }
        #expect(try text(28, 52) == "图" && text(61, 99) == "ca" && text(101, 400) == "fe\u{301}👨‍👩‍👧")
        #expect(try text(121, 99) == "f", "Dragging back selects the same letters")
        let word = try #require(map.word(at: CGPoint(x: 90, y: 15)))
        #expect(map.text(of: word) == "cafe\u{301}" && map.rects(of: word) == [CGRect(x: 60, y: 10, width: 80, height: 20)])
        #expect(map.word(at: CGPoint(x: 55, y: 20)) == nil && map.word(at: CGPoint(x: 90, y: 32)) == nil)
        #expect(map.word(at: CGPoint(x: 90, y: 32), reach: 3) == word && map.word(at: CGPoint(x: 2, y: 2)) == nil)
        #expect(map.contains(CGPoint(x: 90, y: 15), in: word) && !map.contains(CGPoint(x: 20, y: 15), in: word))
        #expect(map.word(at: CGPoint(x: CGFloat.nan, y: 0)) == nil && Self.map([]).all == nil)
    }

    @Test func aBlankBetweenColumnsIsNotText() {
        let line = RecognizedLine(text: "Name Value", box: CGRect(x: 0, y: 0, width: 300, height: 20), segments: [
            .init(range: 0..<4, box: CGRect(x: 0, y: 0, width: 50, height: 20)), .init(range: 5..<10, box: CGRect(x: 250, y: 0, width: 50, height: 20)),
        ])
        #expect(Self.map([line]).character(at: CGPoint(x: 150, y: 10)) == nil)
    }

    @Test func wrappedLinesJoinAndListsKeepTheirBreaks() throws {
        func copied(_ texts: [String], width: CGFloat = 20) throws -> String {
            let map = Self.map(texts.enumerated().map { Self.each($1, x: 0, y: CGFloat($0) * 26, width: width) })
            return map.text(of: try #require(map.all))
        }
        #expect(try copied(["截图之后也应该要可以直接选", "中文字"]) == "截图之后也应该要可以直接选中文字")
        #expect(try copied(["Select text right after the cap-", "ture and copy"], width: 10) == "Select text right after the capture and copy")
        #expect(try copied(["Select text right after the", "capture"], width: 10) == "Select text right after the capture")
        #expect(try copied(["复制", "保存", "取消"]) == "复制\n保存\n取消")
        #expect(try copied(["let a = 1", "let bigger = someFunction(a)"], width: 10) == "let a = 1\nlet bigger = someFunction(a)")
    }

    private static func node(_ shape: AnnotationNode.Shape, filled: Bool = false) -> AnnotationNode {
        var style = AnnotationStyle(color: InkColor(hex: 0), lineWidth: 2)
        style.filled = filled
        return AnnotationNode(shape: shape, style: style)
    }

    // WHY: These words come from the bare screen, so nothing but this filter keeps a covered secret from being copied.
    @Test func aCoveredWordCanNeverBeSelected() throws {
        let secret = RecognizedLine(text: "left CONFIDENTIAL right", box: CGRect(x: 0, y: 10, width: 230, height: 20), segments: [
            .init(range: 0..<4, box: CGRect(x: 0, y: 10, width: 40, height: 20)), .init(range: 5..<17, box: CGRect(x: 50, y: 10, width: 120, height: 20)),
            .init(range: 18..<23, box: CGRect(x: 180, y: 10, width: 50, height: 20)),
        ])
        let map = Self.map([secret, Self.each("公开内容", x: 0, y: 60), RecognizedLine(text: "no boxes", box: CGRect(x: 0, y: 120, width: 80, height: 20))])
        // WHY: At half size and away from the origin, a missing scale or offset cannot pass by luck.
        var document = AnnotationDocument(viewport: CGRect(x: 1000, y: 500, width: 200, height: 100))
        let sliver = CGRect(x: 1080, y: 505, width: 3, height: 3)
        for shape in [AnnotationNode.Shape.redact(.rect(sliver), .solidMask), .redact(.rect(sliver), .smartFill), .redact(.rect(sliver), .mosaic(block: 4)), .redact(.rect(sliver), .blur(radius: 4)),
                      .redact(.brush(points: [CGPoint(x: 1081, y: 506)], width: 3), .solidMask), .rectangle(sliver, cornerRadius: 0), .ellipse(sliver)] {
            document.nodes = [Self.node(shape, filled: true)]
            let shown = map.hiding(document), all = try #require(shown.all)
            #expect(shown.text(of: all) == "left right\n公开内容\nno boxes")
            #expect(shown.word(at: CGPoint(x: 100, y: 20)) == nil && shown.rects(of: all).allSatisfy { !$0.intersects(CGRect(x: 52, y: 12, width: 116, height: 16)) })
        }
        document.nodes = [Self.node(.redact(.rect(CGRect(x: 1000, y: 560, width: 4, height: 4)), .solidMask)), Self.node(.redact(.rect(CGRect(x: 1032, y: 532, width: 2, height: 2)), .solidMask))]
        let shown = map.hiding(document)
        #expect(shown.text(of: try #require(shown.all)) == "left CONFIDENTIAL right\n公开", "Text without boxes disappears as a whole")
        document.nodes = [Self.node(.rectangle(sliver, cornerRadius: 0)), Self.node(.highlighter([CGPoint(x: 1080, y: 506), CGPoint(x: 1090, y: 506)]))]
        #expect(map.hiding(document) == map, "An outline or a highlighter hides nothing")
        document.nodes = [Self.node(.redact(.brush(points: [], width: 4), .solidMask))]
        #expect(map.hiding(document).isEmpty, "A mask that cannot be placed hides everything")
        document.nodes = [Self.node(.spotlight(.rectangle(sliver, cornerRadius: 1), dimAlpha: 0.52), filled: true),
                          Self.node(.spotlight(.ellipse(document.viewport), dimAlpha: 0.68), filled: true)]
        #expect(map.hiding(document) == map)
        let apex = Self.map([Self.each("secret", x: 194, y: 127, width: 2), Self.each("safe", x: 196, y: 158, width: 2)])
        let brush = AnnotationNode.Area.brush(points: [CGPoint(x: 1020, y: 500), CGPoint(x: 1100, y: 580), CGPoint(x: 1180, y: 500)], width: 2)
        document.nodes.append(Self.node(.redact(brush, .smartFill)))
        let kept = apex.hiding(document)
        #expect(kept.text(of: try #require(kept.all)) == "safe")
        document.nodes.removeLast()
        #expect(apex.hiding(document) == apex)
    }

    @Test func turnedPinsSelectTheSameWords() throws {
        let map = Self.map([Self.each("截图文字", x: 40, y: 30)]), upright = CGPoint(x: 50, y: 40)
        let word = try #require(map.word(at: upright)), text = map.text(of: word)
        // WHY: Read off a picture by hand. A round trip alone would also pass with every turn reversed.
        let turned = map.oriented(.init(quarterTurns: 1))
        #expect(turned.shownSize == CGSize(width: 200, height: 400) && turned.rects(of: word) == [CGRect(x: 150, y: 40, width: 20, height: 40)])
        #expect(map.oriented(.init(quarterTurns: 1, flippedHorizontally: true)).rects(of: word) == [CGRect(x: 150, y: 320, width: 20, height: 40)])
        for turns in -1...4 {
            for (x, y) in [(false, false), (true, false), (false, true), (true, true)] {
                let shown = map.oriented(.init(quarterTurns: turns, flippedHorizontally: x, flippedVertically: y)), rect = try #require(shown.rects(of: word).first)
                let hit = try #require(shown.word(at: CGPoint(x: rect.midX, y: rect.midY)))
                #expect(shown.text(of: hit) == text && CGRect(origin: .zero, size: shown.shownSize).contains(rect))
            }
        }
        let frame = CGRect(x: 10, y: 20, width: 100, height: 200), rect = turned.rect(turned.rects(of: word)[0], shownIn: frame)
        #expect(rect == CGRect(x: 85, y: 40, width: 10, height: 20))
        #expect(turned.word(at: turned.pixel(CGPoint(x: rect.midX, y: rect.midY), shownIn: frame)) == word)
    }

    @Test func theBriefNamesEveryNumberInThePictureAndFilledShapesCoverWords() {
        var style = AnnotationStyle(color: InkColor(red: 1, green: 0, blue: 0), lineWidth: 3)
        func badge(_ number: Int, _ x: CGFloat, _ note: String) -> AnnotationNode { .init(shape: .counter(number, center: CGPoint(x: x, y: -25)), style: style, note: note) }
        var document = AnnotationDocument(viewport: CGRect(x: -100, y: -50, width: 200, height: 100))
        document.nodes = [badge(2, 50, ""), badge(1, 0, "Too wide.\n Use 24 px"), badge(3, 400, "cropped away")]
        #expect(AgentBrief.text(for: document, picture: "/tmp/a b.png", legend: "Key") == "/tmp/a b.png\nKey\n1. Too wide.  Use 24 px (50%, 25%)\n2. (75%, 25%)"
            && AgentBrief.text(for: document, picture: nil, legend: "Key", page: CGRect(x: -100, y: -50, width: 400, height: 250)).hasSuffix("2. (38%, 10%)"))
        // WHY: The name comes from the live app. Whatever the picture hides, by a cover, the crop or a number moved away, the words must hide too.
        document.nodes[1].subject = NamedElement(role: "button", name: "Save\n \"all\"", frame: CGRect(x: -20, y: -35, width: 40, height: 20), point: CGPoint(x: 0, y: -25))
        func first(_ document: AnnotationDocument) -> Substring? { AgentBrief.text(for: document, picture: nil, legend: "Key").split(separator: "\n").dropFirst().first }
        #expect(first(document) == "1. Too wide.  Use 24 px — button \"Save 'all'\" (50%, 25%)")
        var secret = document; secret.nodes[1].subject?.name = String(repeating: "x ", count: 30) + "ghp_" + String(repeating: "a1", count: 18)
        #expect(first(secret) == "1. Too wide.  Use 24 px — button (50%, 25%)")
        var covered = document, cropped = document, moved = document
        covered.nodes.append(.init(shape: .redact(.rect(CGRect(x: 15, y: -30, width: 30, height: 5)), .mosaic(block: 4)), style: style))
        cropped.viewport = CGRect(x: -19.5, y: -50, width: 200, height: 100); moved.nodes[1].shape = .counter(1, center: CGPoint(x: 5, y: -25))
        #expect([covered, cropped, moved].allSatisfy { first($0)?.contains("Save") == false })
        document.nodes = []; #expect(AgentBrief.text(for: document, picture: nil, legend: "Key").isEmpty)
        let box = CGRect(x: 0, y: 0, width: 9, height: 9), open = AnnotationNode(shape: .rectangle(box, cornerRadius: 0), style: style)
        style.filled = true
        #expect(!open.coversWords && [.rectangle(box, cornerRadius: 0), .ellipse(box)].allSatisfy { AnnotationNode(shape: $0, style: style).coversWords })
    }
}
