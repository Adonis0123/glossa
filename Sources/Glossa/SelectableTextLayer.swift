import AppKit
import GlossaCore

/// One run of selectable text in an image pane: a translated paragraph on the right, one recognised line on the left.
struct TextPiece: Equatable {
    /// Reading-order key; a piece keeps its place in the text while others arrive.
    var id: Int
    var text: String
    /// Where the text sits, in image pixels with the origin at the top-left.
    var rect: CGRect
    var fontSize: CGFloat
    var bold = false
    /// Extra space after each character, so a line spans the width of the original line it stands for.
    var kern: CGFloat = 0
    /// Width at which the text wraps.
    var wrapWidth: CGFloat
    /// What follows this piece in the copied text when another piece comes after it.
    var separator = "\n\n"
    struct Word: Equatable {
        let range: NSRange
        let box: CGRect
    }
    var words: [Word] = []

    /// Vision indexes Characters before trimming. TextKit indexes UTF-16 after trimming.
    static func words(in line: RecognizedLine, trimmed: String) -> [Word] {
        guard !line.segments.isEmpty, !trimmed.isEmpty, let visible = line.text.range(of: trimmed) else { return [] }
        let skip = line.text.distance(from: line.text.startIndex, to: visible.lowerBound)
        var indices = trimmed.indices.map { $0.utf16Offset(in: trimmed) }
        indices.append(trimmed.utf16.count)
        let words: [Word] = line.segments.compactMap { segment in
            guard segment.range.lowerBound >= skip, !segment.range.isEmpty,
                  segment.range.upperBound - skip < indices.count else { return nil }
            let bounds = segment.box.intersection(line.box)
            guard !bounds.isEmpty, bounds.minX.isFinite, bounds.maxX.isFinite else { return nil }
            let start = indices[segment.range.lowerBound - skip]
            return Word(range: NSRange(location: start, length: indices[segment.range.upperBound - skip] - start), box: bounds)
        }
        return joinedValues(words, in: trimmed)
    }

    /// The platform splits times, references and addresses into words. Join only
    /// complete, adjacent words inside a compact value. A drag can still select any part.
    private static let compactValues = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])(?:[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]{1,253}\.[A-Za-z]{2,63}|[0-9]{1,4}:[0-9]{1,2}(?::[0-9]{2})?|[0-9]{1,4}/[0-9]{1,4}(?:/[0-9]{1,4})?|(?=[A-Za-z0-9_-]{0,31}[0-9])[A-Za-z0-9]+(?:[-_][A-Za-z0-9]+)+)(?![A-Za-z0-9_])"#
    )

    private static func joinedValues(_ words: [Word], in text: String) -> [Word] {
        guard words.count > 1, text.contains(where: { "@:/-_".contains($0) }) else { return words }
        let ranges = compactValues.matches(in: text, range: NSRange(location: 0, length: text.utf16.count))
        guard !ranges.isEmpty else { return words }
        var result: [Word] = []
        var index = 0
        for match in ranges {
            while index < words.count, words[index].range.location < match.range.location {
                result.append(words[index])
                index += 1
            }
            guard index < words.count, words[index].range.location == match.range.location else { continue }
            var end = index
            var box = words[index].box
            while end < words.count, NSMaxRange(words[end].range) <= NSMaxRange(match.range) {
                box = box.union(words[end].box)
                end += 1
            }
            guard end > index + 1, NSMaxRange(words[end - 1].range) == NSMaxRange(match.range) else { continue }
            result.append(Word(range: match.range, box: box))
            index = end
        }
        result.append(contentsOf: words[index...])
        return result
    }

    var attributes: [NSAttributedString.Key: Any] {
        var attributes = TextLayout.attributes(size: fontSize, bold: bold, color: .clear)
        if kern != 0 { attributes[.kern] = kern }
        return attributes
    }

    /// A translated paragraph, laid out exactly as the renderer painted it.
    init(_ text: TranslatedImageRenderer.PlacedText) {
        id = text.block
        self.text = text.text
        rect = text.placement.rect
        fontSize = text.placement.fontSize
        bold = text.placement.bold
        wrapWidth = text.placement.rect.width
    }

    init(id: Int, text: String, rect: CGRect, fontSize: CGFloat, bold: Bool = false, kern: CGFloat = 0, wrapWidth: CGFloat, separator: String = "\n\n") {
        self.id = id
        self.text = text
        self.rect = rect
        self.fontSize = fontSize
        self.bold = bold
        self.kern = kern
        self.wrapWidth = wrapWidth
        self.separator = separator
    }

    /// The original image's text, one piece per recognised line, sized and spaced to cover that line's box.
    /// Lines of one paragraph are joined by a line break, paragraphs by a blank line.
    static func lines(of blocks: [ImageTextBlock]) -> [TextPiece] {
        var pieces: [TextPiece] = []
        for block in blocks {
            for (index, line) in block.lines.enumerated() {
                let text = line.text.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty, line.box.width > 0, line.box.height > 0 else { continue }
                // A trial size gives the font size whose lines are as tall as the box; spacing then makes the
                // line as wide as the box.
                func measure(_ size: CGFloat) -> CGSize {
                    TextLayout.Typeset(TextLayout.attributed(text, size: size, bold: false, color: .black), width: TextLayout.containerHeight).usedSize
                }
                let trial: CGFloat = 20, trialSize = measure(trial)
                guard trialSize.height > 0 else { continue }
                let fontSize = trial * line.box.height / trialSize.height
                let kern = (line.box.width - measure(fontSize).width) / CGFloat(max((text as NSString).length, 1))
                var piece = TextPiece(
                    id: pieces.count, text: text, rect: line.box, fontSize: fontSize, kern: kern,
                    // Room to spare so rounding never wraps a line.
                    wrapWidth: line.box.width * 2 + fontSize * 4,
                    separator: index < block.lines.count - 1 ? "\n" : "\n\n"
                )
                piece.words = words(in: line, trimmed: text)
                pieces.append(piece)
            }
        }
        return pieces
    }
}

/// Selectable text laid over an image pane, so text in the image selects and copies like text in a document.
///
/// All pieces live in one text storage in reading order, so copied text is a piece of `text`. One layout manager
/// lays them out in one text container per piece, each in a read-only text view at the piece's rect; linked text
/// views share one selection, so ⌘A selects everything. Dragging is tracked here: a drag may start anywhere in the
/// pane (margins, gaps between lines) and runs on across pieces, always taking the nearest text position.
///
/// Coordinates inside the layer are image pixels, origin top-left; the layer scales them to the pane's points.
@MainActor
final class SelectableTextLayer: NSView, NSLayoutManagerDelegate {
    enum Pane {
        /// The original image: invisible text over the image's own text, with a see-through highlight.
        case original
        /// The translated image: text laid out exactly like the painted translations, drawn when selected.
        case translated
    }

    private struct Entry {
        var piece: TextPiece
        let view: SelectableTextView
        var length: Int { (piece.text as NSString).length }
        var separatorLength: Int { (piece.separator as NSString).length }
    }

    let pane: Pane
    /// Called whenever the selection changes.
    var onSelectionChange: (() -> Void)?
    var clickSelectsWord = false {
        didSet {
            guard oldValue != clickSelectsWord else { return }
            updateTrackingAreas()
        }
    }
    private struct EarlyPick: Equatable {
        let start: CGPoint
        let end: CGPoint?
        let extendHan: Bool
    }
    private var reading = false
    private var earlyPick: EarlyPick? {
        didSet {
            guard oldValue != earlyPick else { return }
            for point in [oldValue?.start, oldValue?.end, earlyPick?.start, earlyPick?.end].compactMap({ $0 }) {
                let mark = target(at: point)
                setNeedsDisplay(mark.insetBy(dx: -mark.width, dy: -mark.height))
            }
        }
    }
    private var wordTracking: NSTrackingArea?
    private var hoveredWord: CGRect? {
        didSet { invalidateWord(oldValue, hoveredWord) }
    }
    private(set) var selectedWord: CGRect? {
        didSet {
            (manager as? SeeThroughSelectionLayoutManager)?.drawsExactSelection = selectedWord != nil
            invalidateWord(oldValue, selectedWord)
        }
    }
    private let storage = NSTextStorage()
    private let manager: NSLayoutManager
    private var displayedTheme = Theme.current
    private var entries: [Entry] = []
    private var offsets: [Int] = []
    private var frames: [CGRect] = []
    private var extent = CGRect.null
    private var anchor: Int?
    private var painted: [NSRange] = []
    private var updating = false
    private var dragging = false
    private var deferredPieces: [TextPiece]?
    var copied: ((Bool) -> Void)?
    /// Separator characters: the first newline after a piece ends its container, the others take no space.
    private var containerBreaks: Set<Int> = []
    private var hiddenBreaks: Set<Int> = []

    init(frame: CGRect, pixelSize: CGSize, pane: Pane) {
        self.pane = pane
        manager = pane == .original ? SeeThroughSelectionLayoutManager() : SelectionLayoutManager()
        super.init(frame: frame)
        setBoundsSize(pixelSize)
        storage.addLayoutManager(manager)
        manager.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The whole text, as copied with ⌘A ⌘C.
    var text: String { storage.string }
    var textViews: [NSTextView] { entries.map(\.view) }
    var pieces: [TextPiece] { entries.map(\.piece) }
    var selectedRanges: [NSRange] { entries.first?.view.selectedRanges.map(\.rangeValue) ?? [] }
    var selectedText: String {
        ReadOnlyTextView.plainText(text, ranges: selectedRanges) ?? ""
    }

    var hasSelection: Bool { selectedRanges.contains { $0.length > 0 } }

    func clearSelection() {
        anchor = nil
        earlyPick = nil
        if hasSelection { entries.first?.view.setSelectedRange(NSRange(location: 0, length: 0)) }
    }

    /// A later block can arrive before a selection. Preserve offsets relative to the
    /// selected pieces, never the absolute position in a growing transcript.
    func show(_ pieces: [TextPiece]) {
        guard !dragging else { deferredPieces = pieces; return }
        if entries.count == pieces.count, zip(entries, pieces).allSatisfy({
            $0.piece == $1 && $0.piece.text.utf16.elementsEqual($1.text.utf16)
        }) { return }
        let selection = selectedRanges.filter { $0.length > 0 }
        let saved = remap(selection, into: pieces)
        let hadFocus = window?.firstResponder.flatMap { $0 as? SelectableTextView }?.textLayer === self
        updating = true
        selectedWord = nil
        hoveredWord = nil
        anchor = nil
        removeSelectionInk()
        // Reuse the layout managers and existing text views. One batched edit avoids
        // reflowing every paragraph for each out-of-order insertion.
        while entries.count > pieces.count {
            let entry = entries.removeLast()
            entry.view.removeFromSuperview()
            manager.removeTextContainer(at: entries.count)
        }
        for (i, piece) in pieces.enumerated() {
            if i == entries.count {
                entries.append(Entry(piece: piece, view: makeView(for: piece, at: i)))
            } else {
                let view = entries[i].view
                if entries[i].piece.wrapWidth != piece.wrapWidth {
                    view.textContainer?.size = TextLayout.container(width: piece.wrapWidth).size
                }
                entries[i].piece = piece
                if view.frame != piece.rect { view.frame = piece.rect }
            }
        }
        updateBreaks()
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: Self.joined(pieces))
        applyAttributes()
        storage.endEditing()
        fitHeights()
        if let first = entries.first?.view {
            let ranges = saved.isEmpty ? [NSRange(location: 0, length: 0)] : saved
            first.setSelectedRanges(ranges.map { NSValue(range: $0) }, affinity: .downstream, stillSelecting: false)
            if hadFocus, !saved.isEmpty { window?.makeFirstResponder(first) }
        }
        updating = false
        if !selection.isEmpty || !saved.isEmpty { selectionDidChange() }
    }

    private func remap(_ ranges: [NSRange], into pieces: [TextPiece]) -> [NSRange] {
        guard !ranges.isEmpty else { return [] }
        var positions: [Int: (Int, Int)] = [:]
        var offset = 0
        for (index, piece) in pieces.enumerated() {
            positions[piece.id] = (index, offset)
            offset += piece.text.utf16.count + piece.separator.utf16.count
        }
        var result: [NSRange] = []
        for range in ranges {
            var previous: Int?
            for (index, entry) in entries.enumerated() {
                let part = NSIntersectionRange(range, NSRange(location: offsets[index], length: entry.length))
                guard part.length > 0 else { continue }
                guard let (next, start) = positions[entry.piece.id],
                      pieces[next].text.utf16.elementsEqual(entry.piece.text.utf16) else { return [] }
                let mapped = NSRange(location: start + (part.location - offsets[index]), length: part.length)
                if let previous, next == previous + 1 {
                    result[result.count - 1] = NSUnionRange(result[result.count - 1], mapped)
                } else {
                    result.append(mapped)
                }
                previous = next
            }
        }
        return result.sorted { $0.location < $1.location }
    }

    // MARK: Selecting with the mouse

    private func invalidateWord(_ previous: CGRect?, _ next: CGRect?) {
        guard previous != next else { return }
        for rect in [previous, next].compactMap({ $0 }) { setNeedsDisplay(rect.insetBy(dx: -5, dy: -5)) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let wordTracking { removeTrackingArea(wordTracking); self.wordTracking = nil }
        hoveredWord = nil
        guard clickSelectsWord, pane == .original else { return }
        let tracking = NSTrackingArea(rect: .zero,
                                      options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
                                      owner: self)
        addTrackingArea(tracking)
        wordTracking = tracking
    }

    override func mouseMoved(with event: NSEvent) {
        guard clickSelectsWord, !dragging else { return }
        let point = convert(event.locationInWindow, from: nil)
        if hoveredWord?.contains(point) == true { return }
        hoveredWord = closestLine(at: point).flatMap { exactWord(in: $0, x: point.x)?.box }
    }

    override func mouseExited(with event: NSEvent) { hoveredWord = nil }

    private func target(at point: CGPoint) -> NSRect {
        let radius = max(1, abs(convert(NSSize(width: 9, height: 9), from: nil).width))
        return NSRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let earlyPick {
            for point in [earlyPick.start, earlyPick.end].compactMap({ $0 }) {
                let circle = NSBezierPath(ovalIn: target(at: point))
                NSColor(Theme.card).setStroke()
                circle.lineWidth = circle.bounds.width * 0.22
                circle.stroke()
                NSColor(Theme.ring).setStroke()
                circle.lineWidth = circle.bounds.width * 0.11
                circle.stroke()
            }
        }
        for (rect, active) in [(hoveredWord, false), (selectedWord, true)] {
            guard let rect, active || rect != selectedWord else { continue }
            let padding = min(rect.height * 0.1, 3)
            let mark = NSBezierPath(roundedRect: rect.insetBy(dx: -padding, dy: -padding),
                                    xRadius: Theme.Radius.sm, yRadius: Theme.Radius.sm)
            NSColor(Theme.ring).withAlphaComponent(active ? 0.31 : 0.11).setFill()
            mark.fill()
            NSColor(Theme.ring).withAlphaComponent(active ? 0.9 : 0.56).setStroke()
            mark.lineWidth = active ? 1.6 : 1
            mark.stroke()
        }
    }

    private func closestLine(at point: CGPoint) -> Int? {
        guard pane == .original, point.x.isFinite, point.y.isFinite else { return nil }
        return entries.indices.lazy.filter { self.entries[$0].piece.rect.insetBy(dx: -1, dy: -2).contains(point) }
            .min { abs(entries[$0].piece.rect.midY - point.y) < abs(entries[$1].piece.rect.midY - point.y) }
    }

    private func exactWord(in index: Int, x: CGFloat) -> TextPiece.Word? {
        var hit: TextPiece.Word?
        for word in entries[index].piece.words where x >= word.box.minX && x <= word.box.maxX {
            if hit != nil { return nil }
            hit = word
        }
        return hit
    }

    private func exactBounds(of range: NSRange) -> CGRect? {
        guard range.length > 0, let index = offsets.lastIndex(where: { $0 <= range.location }) else { return nil }
        let local = NSRange(location: range.location - offsets[index], length: range.length)
        let words = entries[index].piece.words
        guard let start = words.firstIndex(where: { $0.range.location == local.location }),
              exactWord(in: index, x: words[start].box.midX) == words[start] else { return nil }
        var end = local.location
        var box = CGRect.null
        for word in words[start...] {
            guard word.range.location == end, NSMaxRange(word.range) <= NSMaxRange(local) else { return nil }
            box = box.union(word.box)
            end = NSMaxRange(word.range)
            if end == NSMaxRange(local) { return box }
        }
        return nil
    }

    /// Resolve coordinates after scrolling or zooming. The overlay uses a
    /// top-left origin, regardless of how AppKit hosts the document.
    var selectionFrameInWindow: CGRect? {
        guard let root = window?.contentView, let range = selectedRanges.first, range.length > 0 else { return nil }
        var frame = selectedWord ?? .null
        if frame.isNull {
            for index in entries.indices {
                let entry = entries[index]
                guard entry.piece.rect.intersects(visibleRect), let container = entry.view.textContainer else { continue }
                let part = NSIntersectionRange(range, NSRange(location: offsets[index], length: entry.length))
                guard part.length > 0 else { continue }
                let glyphs = manager.glyphRange(forCharacterRange: part, actualCharacterRange: nil)
                let box = manager.boundingRect(forGlyphRange: glyphs, in: container)
                frame = frame.union(entry.view.convert(box, to: self))
            }
        }
        let visible = frame.intersection(visibleRect)
        guard !visible.isEmpty else { return nil }
        var bounds = convert(visible, to: root)
        if !root.isFlipped { bounds.origin.y = root.bounds.maxY - bounds.maxY }
        return bounds
    }

    /// A click needs evidence under the pointer. A drag may start in a margin,
    /// so it continues to use the nearest insertion point instead.
    func wordRange(at point: CGPoint) -> NSRange? {
        guard let i = closestLine(at: point) else { return nil }
        let entry = entries[i], base = offsets[i]
        if let word = exactWord(in: i, x: point.x) {
            return NSRange(location: base + word.range.location, length: word.range.length)
        }
        guard let container = entry.view.textContainer else { return nil }
        let local = entry.view.convert(point, from: self)
        let location = manager.characterIndex(for: local, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
        guard location >= base, location < base + entry.length else { return nil }
        let range = entry.view.selectionRange(forProposedRange: NSRange(location: location, length: 0), granularity: .selectByWord)
        guard range.location != NSNotFound, range.length > 0, range.location >= base, NSMaxRange(range) <= base + entry.length,
              !(storage.string as NSString).substring(with: range).allSatisfy(\.isWhitespace) else { return nil }
        return range
    }

    /// Keep the system word boundary for single clicks. A second click can
    /// include neighbouring Han words, up to punctuation or a line break.
    private func hanPhrase(containing range: NSRange) -> NSRange {
        let string = storage.string
        func isHan(_ character: Character) -> Bool {
            character.unicodeScalars.first?.properties.isIdeographic == true
        }
        guard let word = Range(range, in: string), string[word].allSatisfy(isHan) else { return range }
        var start = word.lowerBound, end = word.upperBound
        while start > string.startIndex {
            let previous = string.index(before: start)
            guard isHan(string[previous]) else { break }
            start = previous
        }
        while end < string.endIndex, isHan(string[end]) { string.formIndex(after: &end) }
        return NSRange(start..<end, in: string)
    }

    @discardableResult
    func selectWord(at point: CGPoint, extendHan: Bool = false) -> Bool {
        guard var range = wordRange(at: point), let view = entries.first?.view else { return false }
        if extendHan && clickSelectsWord { range = hanPhrase(containing: range) }
        window?.makeFirstResponder(view)
        anchor = nil
        view.setSelectedRange(range)
        return true
    }

    /// Keep only image coordinates while Vision is busy. Never queue a
    /// clipboard write or carry a gesture to another document or retry.
    func updateRecognition(reading: Bool, ready: Bool) {
        self.reading = reading && clickSelectsWord && pane == .original
        guard !self.reading, earlyPick != nil else { return }
        guard ready, clickSelectsWord else { earlyPick = nil; return }
        // Selection publishes back into SwiftUI. Wait until updateNSView ends.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window?.isVisible == true, !self.reading else { return }
            self.resolveEarlyPick()
        }
    }

    func rememberPick(at point: CGPoint, to end: CGPoint? = nil, extendHan: Bool = false) {
        guard reading, bounds.contains(point) else { earlyPick = nil; return }
        earlyPick = EarlyPick(start: point, end: end, extendHan: extendHan)
    }

    func resolveEarlyPick() {
        guard let pick = earlyPick, let view = entries.first?.view else { return }
        earlyPick = nil
        guard !hasSelection, clickSelectsWord else { return }
        if let end = pick.end {
            let start = characterIndex(at: pick.start)
            let range = selection(from: start, to: end)
            guard range.length > 0 else { return }
            window?.makeFirstResponder(view)
            anchor = start
            view.setSelectedRange(range)
        } else {
            _ = selectWord(at: pick.start, extendHan: pick.extendHan)
        }
    }

    /// A drag that starts beside the text still selects, from the nearest text position.
    override func mouseDown(with event: NSEvent) {
        guard let view = entries.first?.view else {
            window?.makeFirstResponder(self)
            guard reading else { return }
            let pressed = event.locationInWindow
            let point = convert(pressed, from: nil)
            TextDrag.track(event, in: self) { location, _ in
                let drag = hypot(location.x - pressed.x, location.y - pressed.y) > 3
                rememberPick(at: point, to: drag ? convert(location, from: nil) : nil, extendHan: event.clickCount == 2)
            }
            return
        }
        trackSelection(from: event, in: view)
    }

    /// A single-click drag, tracked here rather than by the text view: a text view maps the pointer only into its
    /// own piece, so its drag would stop at the piece's end instead of running on into the next one.
    func trackSelection(from event: NSEvent, in view: NSTextView) {
        guard let window else { return }
        earlyPick = nil
        let current = view.selectedRange()
        let pressed = event.locationInWindow
        let start = characterIndex(at: convert(pressed, from: nil))
        let pickWord = (clickSelectsWord || event.clickCount == 2) && !event.modifierFlags.contains(.shift)
        let origin = Self.origin(start, extending: event.modifierFlags.contains(.shift),
                                 anchor: anchor, selection: current)
        anchor = origin
        window.makeFirstResponder(view)
        hoveredWord = nil
        dragging = true
        defer {
            dragging = false
            if let deferred = deferredPieces {
                deferredPieces = nil
                show(deferred)
            }
        }
        var last: NSRange?
        var click = pickWord
        TextDrag.track(event, in: self) { location, done in
            if click && hypot(location.x - pressed.x, location.y - pressed.y) > 3 { click = false }
            if click {
                guard done else { return }
                if selectWord(at: convert(pressed, from: nil), extendHan: event.clickCount == 2) { return }
            }
            let range = selection(from: origin, to: convert(location, from: nil))
            if range != last || done {
                view.setSelectedRange(range, affinity: .downstream, stillSelecting: !done)
                last = range
            }
        }
    }

    static func origin(_ start: Int, extending: Bool, anchor: Int?, selection: NSRange) -> Int {
        guard extending, selection.location != NSNotFound else { return start }
        if let anchor, anchor == selection.location || anchor == NSMaxRange(selection) { return anchor }
        return start < selection.location + selection.length / 2 ? NSMaxRange(selection) : selection.location
    }

    /// The selection a drag makes from the text position `anchor` to the pointer at `point` (layer coordinates).
    func selection(from anchor: Int, to point: CGPoint) -> NSRange {
        let index = characterIndex(at: point)
        let start = min(max(0, anchor), storage.length)
        let range = NSRange(location: min(start, index), length: abs(index - start))
        return range.length == 0 ? range : (text as NSString).rangeOfComposedCharacterSequences(for: range)
    }

    /// The text position nearest `point` (layer coordinates), as in a text document: above all the text is its
    /// start, below all the text its end. Otherwise the piece level with the point (the nearest across, if several),
    /// or else the nearest one above or below, at the point's position within it: left of a line is the line's
    /// start, right of it the line's end.
    func characterIndex(at point: CGPoint) -> Int {
        guard !frames.isEmpty, point.x.isFinite, point.y.isFinite else { return 0 }
        if point.y < extent.minY { return 0 }
        if point.y > extent.maxY { return storage.length }
        // Distance down the page first, then across: a line beside the point beats a nearer-looking one above it.
        func distance(_ frame: CGRect) -> (CGFloat, CGFloat) {
            (max(frame.minY - point.y, 0, point.y - frame.maxY), max(frame.minX - point.x, 0, point.x - frame.maxX))
        }
        var index = 0
        var best = (CGFloat.infinity, CGFloat.infinity)
        for i in frames.indices {
            let d = distance(frames[i])
            if d < best { index = i; best = d }
            if d == (0, 0) { break }
        }
        let view = entries[index].view, start = offsets[index]
        let local = view.convert(point, from: self)
        let inside = CGPoint(x: min(max(local.x, 0), view.bounds.maxX), y: min(max(local.y, 0), view.bounds.maxY - 0.5))
        let indexInText = view.characterIndexForInsertion(at: inside)
        let end = start + entries[index].length
        guard indexInText > start, indexInText < end else { return min(max(indexInText, start), end) }
        return (text as NSString).rangeOfComposedCharacterSequence(at: indexInText).location
    }

    override func selectAll(_ sender: Any?) {
        guard let view = entries.first?.view else { return }
        window?.makeFirstResponder(view)
        view.selectAll(sender)
    }

    func applyTheme(_ theme: ColorTheme) {
        displayedTheme = theme
        for entry in entries { entry.view.applySelectionTheme(theme, image: true) }
        needsDisplay = true
    }

    /// On the right, selected glyphs are drawn in the theme's selected-text colour over the painted ones; the
    /// rest stay invisible. On the left the glyphs never show: the image's own text shows through the highlight.
    func selectionDidChange(stillSelecting: Bool = false) {
        guard !updating else { return }
        if pane == .translated {
            removeSelectionInk()
            painted = selectedRanges.filter { $0.length > 0 && NSMaxRange($0) <= storage.length }
            for range in painted {
                manager.addTemporaryAttribute(.foregroundColor, value: NSColor(Theme.primaryForeground), forCharacterRange: range)
            }
        }
        if pane == .original {
            let ranges = selectedRanges
            selectedWord = !stillSelecting && ranges.count == 1 ? exactBounds(of: ranges[0]) : nil
        }
        if !stillSelecting { onSelectionChange?() }
    }

    private func removeSelectionInk() {
        for range in painted where NSMaxRange(range) <= storage.length {
            manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
        }
        painted = []
    }

    // MARK: Editing the text

    private func makeView(for piece: TextPiece, at index: Int) -> SelectableTextView {
        let container = TextLayout.container(width: piece.wrapWidth)
        manager.insertTextContainer(container, at: index)
        let view = SelectableTextView(frame: piece.rect, textContainer: container)
        view.applySelectionTheme(displayedTheme, image: true)
        view.copied = { [weak self] success in self?.copied?(success) }
        view.setAccessibilityLabel(pane == .original ? UIStrings.Popover.original : UIStrings.Popover.translation)
        addSubview(view)
        return view
    }

    private static func joined(_ pieces: [TextPiece]) -> String {
        pieces.enumerated().map { $0.offset < pieces.count - 1 ? $0.element.text + $0.element.separator : $0.element.text }.joined()
    }

    /// Each piece's text gets its own attributes. Separators get a tiny font: a newline still counts towards its
    /// line's height, and at full size it would push the neighbouring lines (CJK ones especially, whose fallback
    /// font is shorter) off the painted ones.
    private func applyAttributes() {
        var location = 0
        for entry in entries {
            storage.setAttributes(entry.piece.attributes, range: NSRange(location: location, length: entry.length))
            location += entry.length
            if location < storage.length {
                storage.setAttributes(Self.separatorAttributes, range: NSRange(location: location, length: entry.separatorLength))
            }
            location += entry.separatorLength
        }
    }

    private static let separatorAttributes = TextLayout.attributes(size: 1, bold: false, color: .clear)

    private func updateBreaks() {
        containerBreaks = []
        hiddenBreaks = []
        var location = 0
        offsets.removeAll(keepingCapacity: true)
        for (index, entry) in entries.enumerated() {
            offsets.append(location)
            if index == entries.count - 1 { break }
            location += entry.length
            containerBreaks.insert(location)
            for offset in 1..<max(entry.separatorLength, 1) { hiddenBreaks.insert(location + offset) }
            location += entry.separatorLength
        }
    }

    /// A piece laid out past its planned rect still gets a view tall enough to select all of it.
    private func fitHeights() {
        frames.removeAll(keepingCapacity: true)
        extent = .null
        for entry in entries {
            guard let container = entry.view.textContainer else { continue }
            manager.ensureLayout(for: container)
            let used = manager.usedRect(for: container)
            entry.view.frame.size.height = max(entry.piece.rect.height, used.maxY.rounded(.up))
            frames.append(entry.view.frame)
            extent = extent.union(entry.view.frame)
        }
    }

    nonisolated func layoutManager(
        _ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction, forControlCharacterAt charIndex: Int
    ) -> NSLayoutManager.ControlCharacterAction {
        MainActor.assumeIsolated {
            if containerBreaks.contains(charIndex) { return .containerBreak }
            if hiddenBreaks.contains(charIndex) { return .zeroAdvancement }
            return action
        }
    }
}

/// Draws the selection see-through, active or not, so the original image's own text stays readable under it
/// (an opaque highlight would hide it: the layer's glyphs are invisible there), like Live Text's highlight.
private final class SeeThroughSelectionLayoutManager: SelectionLayoutManager {
    static let opacity: CGFloat = 0.35
    var drawsExactSelection = false

    // TextKit can replace a clear foreground with white selected glyphs in Dark Mode.
    // All glyphs on the original side already exist in the bitmap.
    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {}

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int, forCharacterRange charRange: NSRange, color: NSColor) {
        guard !drawsExactSelection else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        (inactiveFill ?? color).withAlphaComponent(Self.opacity).setFill()
        for index in 0..<rectCount { rectArray[index].fill(using: .sourceOver) }
    }
}

/// One piece of a pane's text: selectable, never editable, glyphs invisible.
final class SelectableTextView: ReadOnlyTextView {
    var textLayer: SelectableTextLayer? { superview as? SelectableTextLayer }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        isEditable = false
        isSelectable = true
        drawsBackground = false
        textContainerInset = .zero
        isVerticallyResizable = false
        isHorizontallyResizable = false
        allowsUndo = false
        usesFontPanel = false
        // Views no longer clip by default; a line-end highlight must not spill past the piece.
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func mouseDown(with event: NSEvent) {
        guard let textLayer, event.clickCount == 1 || (event.clickCount == 2 && textLayer.pane == .original)
        else { return super.mouseDown(with: event) }
        textLayer.trackSelection(from: event, in: self)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        textLayer?.selectionDidChange(stillSelecting: stillSelecting)
    }
}
