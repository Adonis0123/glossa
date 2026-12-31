import AppKit
import GlossaCore

struct PinScreen: Equatable {
    // WHY: Global points from the top left, like every placement. AppKit's flipped rectangles stop here.
    var frame: CGRect
    var visible: CGRect
    var scale: CGFloat = 2

    @MainActor static var mainHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    @MainActor static func current() -> [PinScreen] {
        NSScreen.screens.map {
            PinScreen(frame: PopoverPlacement.topLeftRect(fromAppKit: $0.frame, mainScreenHeight: mainHeight),
                      visible: PopoverPlacement.topLeftRect(fromAppKit: $0.visibleFrame, mainScreenHeight: mainHeight),
                      scale: $0.backingScaleFactor)
        }
    }

    static func nearest(to point: CGPoint, in screens: [PinScreen]) -> PinScreen? {
        func distance(_ screen: PinScreen) -> CGFloat {
            let near = RegionGeometry.clamp(point, to: screen.frame)
            return hypot(near.x - point.x, near.y - point.y)
        }
        return screens.min { distance($0) < distance($1) }
    }
}

// WHY: The part of a point between the whole-point window and the picture inside it, separately for each edge.
struct PinCardInsets: Equatable {
    var top: CGFloat = 0, left: CGFloat = 0, bottom: CGFloat = 0, right: CGFloat = 0

    static let zero = PinCardInsets()

    func card(in frame: CGRect) -> CGRect {
        CGRect(x: frame.minX + left, y: frame.minY + top, width: frame.width - left - right, height: frame.height - top - bottom)
    }
}

enum PinCorner: CaseIterable, Equatable, Sendable {
    case topLeft, topRight, bottomLeft, bottomRight

    var x: Int {
        switch self {
        case .topLeft, .bottomLeft: -1
        case .topRight, .bottomRight: 1
        }
    }

    var y: Int {
        switch self {
        case .topLeft, .topRight: -1
        case .bottomLeft, .bottomRight: 1
        }
    }

    var cursorPosition: NSCursor.FrameResizePosition {
        switch self {
        case .topLeft: .topLeft
        case .topRight: .topRight
        case .bottomLeft: .bottomLeft
        case .bottomRight: .bottomRight
        }
    }

    func point(on rect: CGRect) -> CGPoint {
        CGPoint(x: x < 0 ? rect.minX : rect.maxX, y: y < 0 ? rect.minY : rect.maxY)
    }

    func anchor(on rect: CGRect) -> CGPoint {
        CGPoint(x: x < 0 ? rect.maxX : rect.minX, y: y < 0 ? rect.maxY : rect.minY)
    }
}

// WHY: Drawing, the loupe, the text layer and the thumbnail all use this one map, so they cannot disagree about a pixel.
struct PinGeometry: Equatable {
    static let thumbnailSide: CGFloat = 96
    static let smallestSide: CGFloat = 24
    static let cornerZone: CGFloat = 6
    // WHY: The window needs a backing store for every point. Eight times a full-screen capture would take gigabytes.
    static let largestArea: CGFloat = 8_000_000

    let content: CGSize
    var placement: PinnedItem.Placement
    // WHY: A content point. The thumbnail shrinks towards it, so it appears under the pointer that asked for it.
    var focus: CGPoint

    init(content: CGSize, placement: PinnedItem.Placement) {
        self.content = content
        self.placement = placement
        focus = CGPoint(x: content.width / 2, y: content.height / 2)
    }

    var isSideways: Bool { placement.quarterTurns % 2 != 0 }

    var fullSize: CGSize {
        let size = CGSize(width: content.width * placement.zoom, height: content.height * placement.zoom)
        return isSideways ? CGSize(width: size.height, height: size.width) : size
    }

    var fullFrame: CGRect {
        CGRect(x: placement.center.x - fullSize.width / 2, y: placement.center.y - fullSize.height / 2,
               width: fullSize.width, height: fullSize.height)
    }

    // WHY: The whole picture in small, so the user can tell collapsed pins apart. A cut-out of it could be anything.
    var shrink: CGFloat {
        placement.isThumbnail ? min(1, Self.thumbnailSide / max(fullSize.width, fullSize.height, 1)) : 1
    }

    // WHY: One point of the picture stays where it is, so expanding puts every pixel back.
    private var picture: CGRect {
        let full = fullFrame, scale = shrink
        guard scale < 1 else { return full }
        let point = focus.applying(contentToFull)
        return CGRect(x: full.minX + point.x * (1 - scale), y: full.minY + point.y * (1 - scale), width: full.width * scale, height: full.height * scale)
    }

    // WHY: A long thin strip would shrink to a line that nobody can grab, so its card stays a little larger than the picture.
    var frame: CGRect {
        let picture = picture
        let width = max(picture.width, min(Self.smallestSide, fullSize.width)), height = max(picture.height, min(Self.smallestSide, fullSize.height))
        return picture.insetBy(dx: (picture.width - width) / 2, dy: (picture.height - height) / 2)
    }

    // WHY: A translated picture is already turned. Its loupe needs the same place on screen without turning it again.
    var asShown: PinGeometry {
        var upright = placement
        (upright.quarterTurns, upright.flippedHorizontally, upright.flippedVertically) = (0, false, false)
        return PinGeometry(content: isSideways ? CGSize(width: content.height, height: content.width) : content, placement: upright)
    }

    // WHY: macOS puts windows on whole points only. The window takes the whole points around the picture, and the picture keeps
    // its exact pixels inside. Otherwise a one-pixel step or an odd number of pixels would shift it or leave a gap at the border.
    static func window(for card: CGRect, scale: CGFloat) -> (frame: CGRect, insets: PinCardInsets) {
        let resolution = max(scale, 1)
        func snapped(_ value: CGFloat) -> CGFloat { (value * resolution).rounded() / resolution }
        let minX = snapped(card.minX), minY = snapped(card.minY), maxX = snapped(card.maxX), maxY = snapped(card.maxY)
        let left = minX.rounded(.down), top = minY.rounded(.down), right = maxX.rounded(.up), bottom = maxY.rounded(.up)
        return (CGRect(x: left, y: top, width: right - left, height: bottom - top),
                PinCardInsets(top: minY - top, left: minX - left, bottom: bottom - maxY, right: right - maxX))
    }

    // WHY: Whole numbers instead of sine and cosine, so four turns return exactly the first picture.
    var orientation: CGAffineTransform {
        let turn = switch ((placement.quarterTurns % 4) + 4) % 4 {
        case 1: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
        case 2: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0)
        case 3: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
        default: CGAffineTransform.identity
        }
        return CGAffineTransform(scaleX: placement.flippedHorizontally ? -1 : 1, y: placement.flippedVertically ? -1 : 1).concatenating(turn)
    }

    // WHY: Both sides start at the top left. Mirroring comes before turning, so a turn is clockwise on a mirrored pin too.
    var contentToFull: CGAffineTransform {
        CGAffineTransform(translationX: -content.width / 2, y: -content.height / 2)
            .concatenating(orientation)
            .concatenating(CGAffineTransform(scaleX: placement.zoom, y: placement.zoom))
            .concatenating(CGAffineTransform(translationX: fullSize.width / 2, y: fullSize.height / 2))
    }

    func contentPoint(at global: CGPoint) -> CGPoint {
        CGPoint(x: (global.x - picture.minX) / shrink, y: (global.y - picture.minY) / shrink).applying(contentToFull.inverted())
    }

    func pixel(at global: CGPoint, in size: CGSize) -> (x: Int, y: Int)? {
        guard frame.contains(global) else { return nil }
        let point = contentPoint(at: global), x = point.x * size.width / content.width, y = point.y * size.height / content.height
        // WHY: On a turned pin the first point inside the frame can be the far edge of the picture. It still shows the last pixel.
        let slack = 1e-6
        guard x >= -slack, y >= -slack, x <= size.width + slack, y <= size.height + slack else { return nil }
        func index(_ value: CGFloat, _ count: CGFloat) -> Int { min(max(Int(value.rounded(.down)), 0), Int(count) - 1) }
        return (index(x, size.width), index(y, size.height))
    }

    var zoomRange: ClosedRange<CGFloat> {
        let allowed = PinnedItem.Placement.zoomRange, area = max(content.width * content.height, 1)
        let most = min(allowed.upperBound, max(1, (Self.largestArea / area).squareRoot()))
        let least = max(allowed.lowerBound, min(1, Self.smallestSide / max(min(content.width, content.height), 1)))
        return least...most
    }

    mutating func zoom(by factor: CGFloat, around anchor: CGPoint) {
        guard factor.isFinite, factor > 0, !placement.isThumbnail else { return }
        let next = min(max(placement.zoom * factor, zoomRange.lowerBound), zoomRange.upperBound)
        placement.zoom(by: next / placement.zoom, around: anchor)
    }

    func corner(at global: CGPoint) -> PinCorner? {
        let area = frame
        guard global.x >= area.minX, global.x <= area.maxX, global.y >= area.minY, global.y <= area.maxY else { return nil }
        // WHY: On a synthetic tiny pin the four corners must never meet in the middle and steal dragging.
        let reachX = min(Self.cornerZone, area.width / 4), reachY = min(Self.cornerZone, area.height / 4)
        guard reachX > 0, reachY > 0 else { return nil }
        let across = global.x <= area.minX + reachX ? -1 : global.x >= area.maxX - reachX ? 1 : 0
        let down = global.y <= area.minY + reachY ? -1 : global.y >= area.maxY - reachY ? 1 : 0
        guard across != 0, down != 0 else { return nil }
        return PinCorner.allCases.first { $0.x == across && $0.y == down }
    }

    mutating func resize(_ corner: PinCorner, from start: CGPoint, to point: CGPoint) {
        guard !placement.isThumbnail else { return }
        let area = fullFrame, w = max(area.width, 1), h = max(area.height, 1)
        let anchor = corner.anchor(on: area), origin = corner.point(on: area)
        let target = CGPoint(x: origin.x + point.x - start.x, y: origin.y + point.y - start.y)
        let spanX = (target.x - anchor.x) * CGFloat(corner.x), spanY = (target.y - anchor.y) * CGFloat(corner.y)
        let factor = max(0.01, (spanX * w + spanY * h) / (w * w + h * h))
        zoom(by: factor, around: anchor)
    }

    mutating func turn(by quarters: Int) { placement.quarterTurns = (((placement.quarterTurns + quarters) % 4) + 4) % 4 }

    // WHY: Mirroring is stored before the turn. On a sideways pin the other axis is the one the user sees as horizontal.
    mutating func flip(horizontally: Bool) {
        if horizontally != isSideways { placement.flippedHorizontally.toggle() } else { placement.flippedVertically.toggle() }
    }

    mutating func toggleThumbnail(at global: CGPoint) {
        if !placement.isThumbnail { focus = contentPoint(at: RegionGeometry.clamp(global, to: fullFrame)) }
        placement.isThumbnail.toggle()
    }

    mutating func move(dx: CGFloat, dy: CGFloat) {
        placement.center.x += dx
        placement.center.y += dy
    }

    func touches(_ screens: [PinScreen]) -> Bool {
        screens.contains { let shown = $0.frame.intersection(frame); return shown.width > 0 && shown.height > 0 }
    }

    // WHY: The menu bar and the Dock draw over floating windows, so a pin on top of them needs a higher level.
    func overlapsSystemBars(of screens: [PinScreen]) -> Bool {
        screens.contains {
            let shown = $0.frame.intersection(frame)
            return shown.width > 0 && shown.height > 0 && !$0.visible.insetBy(dx: -0.01, dy: -0.01).contains(shown)
        }
    }

    // WHY: A sliver behind a screen edge cannot be grabbed again. Ask for a piece large enough to drag.
    func rescue(in screens: [PinScreen], reachableIn area: KeyPath<PinScreen, CGRect> = \.visible) -> CGVector? {
        let frame = frame, grip = CGSize(width: min(40, frame.width), height: min(40, frame.height))
        let isReachable = screens.contains {
            let shown = $0[keyPath: area].intersection(frame)
            return !shown.isNull && shown.width >= grip.width && shown.height >= grip.height
        }
        guard !isReachable, let home = PinScreen.nearest(to: CGPoint(x: frame.midX, y: frame.midY), in: screens)?.visible else { return nil }
        func shift(_ low: CGFloat, _ high: CGFloat, _ start: CGFloat, _ end: CGFloat) -> CGFloat {
            low < start || high - low > end - start ? start - low : high > end ? end - high : 0
        }
        return CGVector(dx: shift(frame.minX, frame.maxX, home.minX, home.maxX), dy: shift(frame.minY, frame.maxY, home.minY, home.maxY))
    }

    func snap(to screens: [PinScreen], siblings: [CGRect] = [], within reach: CGFloat = 20, siblingReach: CGFloat = 12) -> CGVector {
        let frame = frame, near = frame.insetBy(dx: -siblingReach, dy: -siblingReach)
        func closest(_ edges: [CGFloat], _ pins: [CGFloat]) -> CGFloat {
            (edges.filter { abs($0) <= reach } + pins.filter { abs($0) <= siblingReach }).min { abs($0) < abs($1) } ?? 0
        }
        let areas = PinScreen.nearest(to: CGPoint(x: frame.midX, y: frame.midY), in: screens).map { [$0.visible, $0.frame] } ?? []
        // WHY: Two pins can only sit side by side when they share some height, or stack when they share some width.
        let beside = siblings.filter { $0.minY < near.maxY && $0.maxY > near.minY }, stacked = siblings.filter { $0.minX < near.maxX && $0.maxX > near.minX }
        return CGVector(dx: closest(areas.flatMap { [$0.minX - frame.minX, $0.maxX - frame.maxX] },
                                    siblings.flatMap { [$0.minX - frame.minX, $0.maxX - frame.maxX] } + beside.flatMap { [$0.maxX - frame.minX, $0.minX - frame.maxX] }),
                        dy: closest(areas.flatMap { [$0.minY - frame.minY, $0.maxY - frame.maxY] },
                                    siblings.flatMap { [$0.minY - frame.minY, $0.maxY - frame.maxY] } + stacked.flatMap { [$0.maxY - frame.minY, $0.minY - frame.maxY] }))
    }
}

enum PinWheel: Equatable {
    case ignore
    case zoom(CGFloat)
    case opacity(Double)

    // WHY: Momentum keeps sending events after the fingers lift. A page scrolled past a pin must not zoom it.
    static func decide(delta: CGFloat, isPrecise: Bool, isInverted: Bool, isCoasting: Bool, flags: NSEvent.ModifierFlags) -> Self {
        let keys = flags.intersection([.command, .control, .option, .shift])
        guard delta != 0, delta.isFinite, !isCoasting, keys.isEmpty || keys == .command || keys == .control else { return .ignore }
        // WHY: Natural scrolling flips the sign. Rolling away from the user always means larger.
        let away = isInverted ? -delta : delta
        let step = isPrecise ? away / 20 : (away < 0 ? -1 : 1) * min(max(abs(away), 1), 3)
        return keys.isEmpty ? .zoom(pow(1.1, step)) : .opacity(Double(step) * 0.05)
    }
}
