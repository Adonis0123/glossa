import CoreGraphics

// WHY: Where Copy and Translate appear for selected words, on the frozen screen and on a pin. Points count from the top left.
enum WordsBarPlacement {
    static let gap: CGFloat = 6
    static let peerGap: CGFloat = 8
    static let handleClearance: CGFloat = 12

    // WHY: The nearest free place wins. Text the user may still want to select is never covered while another place is free.
    static func frame(_ size: CGSize, selected: [CGRect], text: [CGRect], area: CGRect, in bounds: CGRect,
                      outsideGap: CGFloat = gap, avoiding taken: [CGRect] = []) -> CGRect {
        guard let first = selected.min(by: { $0.minY < $1.minY }), let last = selected.max(by: { $0.maxY < $1.maxY }) else { return CGRect(origin: bounds.origin, size: size) }
        func place(_ x: CGFloat, _ y: CGFloat) -> CGRect {
            CGRect(origin: CGPoint(x: max(bounds.minX, min(x, bounds.maxX - size.width)), y: y), size: size)
        }
        // WHY: Peer HUD bars need 8pt breathing room; tiny 12pt grip boxes already carry their own padding.
        func conflicts(_ rect: CGRect, with other: CGRect) -> Bool {
            let pad = other.width > 24 ? peerGap : 0
            return other.insetBy(dx: -pad, dy: 0).intersects(rect)
        }
        func peerAligned(_ rect: CGRect, outsideAbove: Bool?) -> CGRect {
            guard let outsideAbove else { return rect }
            guard let peer = taken.first(where: { $0.width > size.width && $0.minY < rect.maxY + gap && $0.maxY > rect.minY - gap }) else {
                return rect
            }
            let centeredY = peer.midY - size.height / 2
            let validY = outsideAbove ? centeredY + size.height <= area.minY - outsideGap : centeredY >= area.maxY + outsideGap
            return validY ? place(rect.minX, centeredY) : rect
        }
        func bandCost(_ y: CGFloat) -> CGFloat {
            let band = CGRect(x: bounds.minX, y: y - gap, width: bounds.width, height: size.height + gap * 2)
            return taken.contains { $0.width > size.width && $0.intersects(band) } ? max(area.height, size.height * 2) : 0
        }
        let above = first.minY - gap - size.height
        let overY = area.minY - outsideGap - size.height, underY = area.maxY + outsideGap
        let insideCandidates: [(frame: CGRect, cost: CGFloat, outsideAbove: Bool?)] = [
            (place(first.minX, above), 0, nil),
            (place(last.minX, last.maxY + gap), 0, nil),
        ].filter { outsideGap <= gap || ($0.frame.minY >= area.minY && $0.frame.maxY <= area.maxY) }
        let rows: [(frame: CGRect, cost: CGFloat, outsideAbove: Bool?)] = insideCandidates + [
            (peerAligned(place(first.minX, overY), outsideAbove: true), first.minY - area.minY + bandCost(overY), true),
            (peerAligned(place(last.minX, underY), outsideAbove: false), area.maxY - last.maxY + bandCost(underY), false),
        ]
        // WHY: The size label, handles and the toolbar share these rows. Stepping past a chain of obstacles beats going back over the text.
        var options = rows
        for _ in 0..<2 {
            var next: [(frame: CGRect, cost: CGFloat, outsideAbove: Bool?)] = []
            for candidate in options {
                for other in taken where conflicts(candidate.frame, with: other) {
                    let step = other.width > 24 ? peerGap : gap
                    for x in [other.maxX + step, other.minX - step - size.width] {
                        let moved = peerAligned(place(x, candidate.frame.minY), outsideAbove: candidate.outsideAbove)
                        if !options.contains(where: { $0.frame == moved }) && !next.contains(where: { $0.frame == moved }) {
                            next.append((moved, candidate.cost + abs(moved.minX - candidate.frame.minX), candidate.outsideAbove))
                        }
                    }
                }
            }
            if next.isEmpty { break }
            options.append(contentsOf: next)
        }
        let verticalPenalty = max(bounds.width, bounds.height)
        for row in rows {
            for other in taken where conflicts(row.frame, with: other) {
                for y in [other.minY - gap - size.height, other.maxY + gap] {
                    let moved = place(row.frame.minX, y)
                    options.append((moved, row.cost + verticalPenalty + abs(moved.minY - row.frame.minY), nil))
                }
            }
        }
        let usable = options.filter { option in
            option.frame.minY >= bounds.minY && option.frame.maxY <= bounds.maxY && !taken.contains { conflicts(option.frame, with: $0) }
        }
        let places = usable.sorted { $0.cost < $1.cost }.map(\.frame)
        if let free = places.first(where: { place in !(text + selected).contains(where: place.intersects) }) ?? places.first { return free }
        return place(first.minX, max(bounds.minY, min(above, bounds.maxY - size.height)))
    }
}
