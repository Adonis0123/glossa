import AppKit

// WHY: A stationary drag outside the view needs autoscroll even without new mouse events. Limit it to 30 Hz.
@MainActor
enum TextDrag {
    static func track(_ event: NSEvent, in view: NSView, update: (CGPoint, Bool) -> Void) {
        guard let window = view.window else { return }
        let initiallyKey = window.isKeyWindow
        var tracked = event
        while true {
            let scrolling = tracked.type == .leftMouseDragged && view.autoscroll(with: tracked)
            let done = tracked.type == .leftMouseUp
            update(tracked.locationInWindow, done)
            if done { return }
            let timeout = Date(timeIntervalSinceNow: scrolling ? 1.0 / 30 : 0.2)
            if let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: timeout,
                                           inMode: .eventTracking, dequeue: true) {
                tracked = next
            } else if view.window !== window || (initiallyKey && !window.isKeyWindow) || NSEvent.pressedMouseButtons & 1 == 0 {
                update(tracked.locationInWindow, true)
                return
            }
        }
    }
}

// ADR-0005: Lazy rows can disappear mid-selection. Keep ranges by paragraph and column.
@MainActor
final class TranscriptSelection {
    typealias Side = ImageTranslation.ImageSide
    struct Cell: Equatable {
        let side: Side
        let index: Int
    }
    private struct Mark: Equatable {
        let row: Int
        let offset: Int
    }

    private weak var document: ImageTranslation?
    private let views = NSHashTable<ResultTextView>.weakObjects()
    private var side: Side?
    private var anchor: Mark?
    private var spans: [Int: [NSRange]] = [:]
    private var applying = false
    private var focusRow: Int?

    // WHY: Canvas ranges always index the unedited OCR lines, even after a longer transcript correction.
    private lazy var originalRows: [NSRange] = {
        var start = 0
        return document?.blocks.map { block in
            let length = block.recognizedText.utf16.count
            defer { start += length + 2 } // WHY: Two newlines separate paragraphs.
            return NSRange(location: start, length: length)
        } ?? []
    }()

    var originalRanges: [NSRange] {
        guard side == .original, let first = spans.keys.min(), let last = spans.keys.max(),
              originalRows.indices.contains(first), originalRows.indices.contains(last),
              let document, document.blocks.indices.contains(last),
              !document.blocks[first...last].contains(where: { $0.correction != nil }),
              let head = spans[first], let start = head.first, let end = spans[last]?.last else { return [] }
        let base = originalRows[first].location
        if first == last { return head.map { NSRange(location: base + $0.location, length: $0.length) } }
        // WHY: A multi-row drag is continuous, including the blank lines.
        let lower = base + start.location
        return [NSRange(location: lower, length: originalRows[last].location + NSMaxRange(end) - lower)]
    }

    func restoreOriginal(_ ranges: [NSRange]) -> Int? {
        side = .original
        anchor = nil
        spans.removeAll(keepingCapacity: true)
        for (index, row) in originalRows.enumerated() {
            for range in ranges {
                let part = NSIntersectionRange(row, range)
                guard part.length > 0 else { continue }
                guard document?.blocks[index].correction == nil else { reset(); return nil }
                spans[index, default: []].append(NSRange(location: part.location - row.location, length: part.length))
            }
        }
        focusRow = spans.keys.min()
        paintAll()
        return focusRow
    }

    init(document: ImageTranslation) { self.document = document }

    func attach(_ view: ResultTextView, at cell: Cell) {
        guard view.transcript !== self || view.cell != cell else { return }
        views.add(view)
        view.transcript = self
        view.cell = cell
        applying = true
        defer { applying = false }
        paint(view)
        if cell.side == .original, cell.index == focusRow {
            // WHY: Lazy rows attach before they have a window.
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, self.focusRow == cell.index, self.document?.viewMode == .text,
                      let view, view.cell == cell, let window = view.window else { return }
                self.focusRow = nil
                if window.firstResponder === window { window.makeFirstResponder(view) }
            }
        }
    }

    func reset() {
        focusRow = nil
        side = nil
        anchor = nil
        spans.removeAll()
        paintAll()
    }

    func combinedText(in view: ResultTextView) -> String? {
        guard !applying, let side, view.cell?.side == side, !spans.isEmpty else { return nil }
        return joined(side)
    }

    func nativeSelection(in view: ResultTextView, at cell: Cell) {
        guard !applying, let document, document.viewMode == .text else { return }
        let ranges = view.selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        let text = ReadOnlyTextView.plainText(view.string, ranges: ranges)
        if text == nil {
            if side == cell.side, spans[cell.index] != nil { document.clearSelection() }
            return
        }
        focusRow = nil
        side = cell.side
        anchor = nil
        spans = [cell.index: ranges]
        paintAll(except: view)
        document.selectTranscript(text ?? "", at: cell.index, side: cell.side)
    }

    func selectAllOriginal() {
        if let view = views.allObjects.first(where: { $0.window != nil && $0.cell?.side == .original }) {
            selectAll(.original, from: view)
        }
    }

    func selectAll(_ column: Side, from view: ResultTextView) {
        guard let document, let last = document.blocks.indices.last else { return }
        view.window?.makeFirstResponder(view)
        side = column
        let start = Mark(row: 0, offset: 0)
        anchor = start
        select(column, from: start, to: Mark(row: last, offset: Int.max), done: true)
    }

    func track(_ event: NSEvent, startingIn view: ResultTextView, at cell: Cell) {
        guard let window = view.window else { return }
        let start = mark(at: event.locationInWindow, column: cell.side, window: window)
            ?? Mark(row: cell.index, offset: 0)
        let extending = event.modifierFlags.contains(.shift) && side == cell.side
        let origin = extending ? (anchor ?? farEnd(from: start) ?? start) : start
        window.makeFirstResponder(view)
        anchor = origin
        side = cell.side
        let scroller = view.enclosingScrollView?.superview?.enclosingScrollView?.documentView ?? view
        var end = start
        TextDrag.track(event, in: scroller) { location, done in
            let next = mark(at: location, column: cell.side, window: window) ?? end
            if next != end || done || event.locationInWindow == location {
                select(cell.side, from: origin, to: next, done: done)
            }
            end = next
        }
    }

    private func farEnd(from mark: Mark) -> Mark? {
        guard let first = spans.keys.min(), let last = spans.keys.max(),
              let head = spans[first]?.first, let tail = spans[last]?.last else { return nil }
        let chooseEnd = mark.row < first || (mark.row == first && mark.offset <= head.location + head.length / 2)
        return chooseEnd ? Mark(row: last, offset: NSMaxRange(tail)) : Mark(row: first, offset: head.location)
    }

    private func mark(at point: CGPoint, column: Side, window: NSWindow) -> Mark? {
        var best: (view: ResultTextView, cell: Cell, distance: CGFloat)?
        for view in views.allObjects {
            guard view.window === window, let cell = view.cell, cell.side == column,
                  view.bounds.height > 0, !view.isHiddenOrHasHiddenAncestor else { continue }
            let rect = view.convert(view.bounds, to: nil)
            let distance = max(0, point.y - rect.maxY, rect.minY - point.y)
            if best == nil || distance < best!.distance { best = (view, cell, distance) }
        }
        guard let (view, cell, _) = best else { return nil }
        let p = view.convert(point, from: nil)
        let length = view.string.utf16.count
        let offset: Int
        if p.y < 0 { offset = 0 }
        else if p.y >= view.bounds.height { offset = length }
        else { offset = min(length, view.characterIndexForInsertion(at: CGPoint(x: min(max(0, p.x), view.bounds.width), y: p.y))) }
        return Mark(row: cell.index, offset: offset)
    }

    private func select(_ column: Side, from a: Mark, to b: Mark, done: Bool) {
        guard let document, document.viewMode == .text else { return }
        focusRow = nil
        let (start, end) = (a.row, a.offset) < (b.row, b.offset) ? (a, b) : (b, a)
        var next: [Int: [NSRange]] = [:]
        for row in start.row...end.row {
            guard let text = document.transcriptText(column, at: row) else { continue }
            let length = text.utf16.count
            let lower = row == start.row ? min(start.offset, length) : 0
            let upper = row == end.row ? min(end.offset, length) : length
            if lower < upper {
                next[row] = [(text as NSString).rangeOfComposedCharacterSequences(for: NSRange(location: lower, length: upper - lower))]
            }
        }
        spans = next
        paintAll()
        guard done else { return }
        if next.isEmpty {
            if document.selection != nil {
                document.clearSelection()
                side = column
                anchor = a
            }
        } else {
            document.selectTranscript(joined(column), at: a.row, side: column)
        }
    }

    private func joined(_ column: Side) -> String {
        spans.keys.sorted().compactMap { row in
            guard let text = document?.transcriptText(column, at: row), let ranges = spans[row] else { return nil }
            return ReadOnlyTextView.plainText(text, ranges: ranges)
        }.joined(separator: "\n\n")
    }

    private func paintAll(except active: ResultTextView? = nil) {
        applying = true
        defer { applying = false }
        for view in views.allObjects where view !== active && view.transcript === self { paint(view) }
    }

    private func paint(_ view: ResultTextView) {
        guard let cell = view.cell else { return }
        let spans = side == cell.side ? self.spans[cell.index] : nil
        let ranges = spans ?? [NSRange(location: 0, length: 0)]
        guard ranges.allSatisfy({ NSMaxRange($0) <= view.string.utf16.count }),
              view.selectedRanges.map(\.rangeValue) != ranges else { return }
        view.setSelectedRanges(ranges.map(NSValue.init(range:)), affinity: .downstream, stillSelecting: false)
    }
}
