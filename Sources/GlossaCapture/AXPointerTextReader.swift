import ApplicationServices
import Foundation
import GlossaCore

public struct AXPointerTextReader: PointerTextReading {
    /// UTF-16 code units on each side of the pointer.
    static let window = 600
    static let maxAncestors = 12
    // WHY: Chromium builds its tree asynchronously after `AXManualAccessibility` is set.
    static let firstEnableDelay: Duration = .milliseconds(200)

    public enum Route: String, Sendable {
        case range
        case textMarker
        case staticText
    }

    struct ProtectedField: Error {}

    public init() {}

    public func sourceText(at point: CGPoint) async throws -> SourceText {
        try await read(at: point).text
    }

    public func read(at point: CGPoint) async throws -> (text: SourceText, route: Route) {
        try Task.checkCancellation()
        guard AXIsProcessTrusted() else { throw CaptureError.permissionDenied(.accessibility) }
        guard let hit = AX.element(at: point) else { throw CaptureError.noText }
        guard AX.string(hit, kAXSubroleAttribute) != "AXSecureTextField" else { throw ProtectedField() }
        if let result = Self.read(hit, at: point) { return result }
        try Task.checkCancellation()
        guard let pid = AX.pid(hit), AccessibilityEnabler.enable(pid: pid) else { throw CaptureError.noText }
        try await Task.sleep(for: Self.firstEnableDelay)
        let refreshed = AX.element(at: point) ?? hit
        guard AX.string(refreshed, kAXSubroleAttribute) != "AXSecureTextField" else { throw ProtectedField() }
        guard let result = Self.read(refreshed, at: point) else { throw CaptureError.noText }
        return result
    }

    static func read(_ hit: AXUIElement, at point: CGPoint) -> (text: SourceText, route: Route)? {
        let names = AX.parameterizedNames(hit)
        if names.contains(kAXRangeForPositionParameterizedAttribute), let text = readRange(hit, at: point) {
            return (text, .range)
        }
        // WHY: Chromium can advertise text markers but return only character bounds on static labels.
        let hasBounds = names.contains(kAXBoundsForRangeParameterizedAttribute)
        let staticLabel = hasBounds && AX.string(hit, kAXRoleAttribute) == kAXStaticTextRole
        if staticLabel, let text = readStaticText(hit, at: point) { return (text, .staticText) }
        var element: AXUIElement? = hit
        var currentNames = names
        for _ in 0..<maxAncestors {
            guard !Task.isCancelled, let current = element else { break }
            if currentNames.contains("AXTextMarkerForPosition"), let text = readTextMarker(current, at: point) {
                return (text, .textMarker)
            }
            element = AX.element(current, kAXParentAttribute)
            currentNames = element.map(AX.parameterizedNames) ?? []
        }
        if !Task.isCancelled, hasBounds, !staticLabel, let text = readStaticText(hit, at: point) {
            return (text, .staticText)
        }
        // WHY: Some controls expose only a static value. Prefer the paragraph from
        // an ancestor, and never infer a position inside a multi-word label.
        if !Task.isCancelled, !hasBounds, AX.string(hit, kAXRoleAttribute) == kAXStaticTextRole,
           let label = AX.string(hit, kAXValueAttribute), label.utf8.count <= 128,
           let word = SentenceLocator.onlyWord(in: label) {
            return (SourceText(text: label, origin: .hover, focusRange: word), .staticText)
        }
        return nil
    }

    static func readRange(_ element: AXUIElement, at point: CGPoint) -> SourceText? {
        guard let pointValue = AX.value(point: point),
              let hitRange = AX.range(AX.parameterized(element, kAXRangeForPositionParameterizedAttribute, pointValue)),
              hitRange.location >= 0, hitRange.location <= Int.max - window else { return nil }
        let total = AX.int(element, kAXNumberOfCharactersAttribute)
            ?? (AX.string(element, kAXValueAttribute)?.utf16.count)
            ?? (hitRange.location + window)
        let span = textWindow(around: hitRange.location, total: total, radius: window)
        guard let rangeValue = AX.value(range: span),
              let text = AX.parameterized(element, kAXStringForRangeParameterizedAttribute, rangeValue) as? String else { return nil }
        return locate(in: text, utf16Offset: hitRange.location - span.location)
    }

    static func readTextMarker(_ element: AXUIElement, at point: CGPoint) -> SourceText? {
        guard let pointValue = AX.value(point: point),
              let marker = AX.parameterized(element, "AXTextMarkerForPosition", pointValue),
              CFGetTypeID(marker) == AXTextMarkerGetTypeID(),
              let paragraph = AX.parameterized(element, "AXParagraphTextMarkerRangeForTextMarker", marker),
              CFGetTypeID(paragraph) == AXTextMarkerRangeGetTypeID(),
              let text = AX.parameterized(element, "AXStringForTextMarkerRange", paragraph) as? String else { return nil }
        let start = AXTextMarkerRangeCopyStartMarker(unsafeDowncast(paragraph, to: AXTextMarkerRange.self))
        let prefixRange = AXTextMarkerRangeCreate(nil, start, unsafeDowncast(marker, to: AXTextMarker.self))
        // WHY: A missing prefix gives no offset. Guessing zero would highlight the first word.
        guard let prefix = AX.parameterized(element, "AXStringForTextMarkerRange", prefixRange) as? String,
              prefix.utf16.count <= text.utf16.count else { return nil }
        return locate(in: text, utf16Offset: prefix.utf16.count)
    }

    static func readStaticText(_ element: AXUIElement, at point: CGPoint) -> SourceText? {
        guard let text = AX.string(element, kAXValueAttribute), !text.isEmpty, text.utf16.count <= maxStaticText else { return nil }
        let offset = characterIndex(at: point, count: text.utf16.count) { index in
            guard let range = AX.value(range: CFRange(location: index, length: 1)),
                  let bounds = AX.parameterized(element, kAXBoundsForRangeParameterizedAttribute, range),
                  CFGetTypeID(bounds) == AXValueGetTypeID() else { return nil }
            var rect = CGRect.zero
            return AXValueGetValue(unsafeDowncast(bounds, to: AXValue.self), .cgRect, &rect) ? rect : nil
        }
        return offset.flatMap { locate(in: text, utf16Offset: $0) }
    }

    static let maxStaticText = 20_000

    // WHY: Binary search assumes left-to-right lines ordered from top to bottom.
    static func characterIndex(at point: CGPoint, count: Int, bounds: (Int) -> CGRect?) -> Int? {
        var lower = 0, upper = count
        var candidate: CGRect?
        while lower < upper {
            guard !Task.isCancelled else { return nil }
            let middle = (lower + upper) / 2
            guard let box = bounds(middle) else { return nil }
            let isBefore = box.maxY <= point.y || (box.minY <= point.y && box.maxX <= point.x)
            if isBefore { lower = middle + 1 } else { upper = middle; candidate = box }
        }
        guard lower < count, let box = candidate, box.insetBy(dx: -1, dy: -1).contains(point) else { return nil }
        return lower
    }

    static func textWindow(around location: Int, total: Int, radius: Int) -> CFRange {
        let lower = max(0, location - radius)
        let upper = min(max(total, location + 1), location + radius)
        return CFRange(location: lower, length: max(0, upper - lower))
    }

    static func locate(in text: String, utf16Offset: Int) -> SourceText? {
        guard !text.isEmpty else { return nil }
        let clamped = min(max(0, utf16Offset), text.utf16.count - 1)
        let utf16Index = text.utf16.index(text.utf16.startIndex, offsetBy: clamped)
        let index = text.rangeOfComposedCharacterSequence(at: utf16Index).lowerBound
        if let hit = SentenceLocator.sourceText(in: text, at: index) { return hit }
        // WHY: Insertion points often land immediately after a word. A single
        // separator is safe to bridge, but a tab or wider gap can separate controls.
        guard clamped == utf16Offset, text[index] == " " || text[index].isPunctuation else { return nil }
        let before = index > text.startIndex ? text.index(before: index) : nil
        let after = text.index(after: index)
        if text[index] == " " {
            guard let before, after < text.endIndex, !text[before].isWhitespace, !text[after].isWhitespace else { return nil }
        }
        if let before, text[before].isLetter || text[before].isNumber {
            return SentenceLocator.sourceText(in: text, at: before)
        }
        guard after < text.endIndex, text[after].isLetter || text[after].isNumber else { return nil }
        return SentenceLocator.sourceText(in: text, at: after)
    }
}
