import CoreGraphics
import Foundation

public enum Permission: String, Sendable, CaseIterable {
    case accessibility
    case screenRecording
}

public enum CaptureError: Error, Sendable, Equatable {
    case permissionDenied(Permission)
    case noText
}

/// Screen points are global, measured from the top left of the main display.
public protocol PointerTextReading: Sendable {
    func sourceText(at point: CGPoint) async throws -> SourceText
}

/// Returns nil without a selection. WHY: A newer clipboard write must survive the read.
public protocol SelectionReading: Sendable {
    func selectedText() async throws -> SourceText?
    // WHY: Simulated Copy is slow. `onMiss` lets the pointer read start as soon as system text shows no selection.
    func selectedText(onMiss: @escaping @Sendable () -> Void) async throws -> SourceText?
}

extension SelectionReading {
    public func selectedText(onMiss: @escaping @Sendable () -> Void) async throws -> SourceText? { try await selectedText() }
}

/// Recognised text in an image, with each line's box in image coordinates (origin top-left, in pixels).
public struct RecognizedLine: Sendable, Equatable {
    public var text: String
    public var box: CGRect
    // WHY: Character offsets keep Vision's indices independent of AppKit's UTF-16 storage.
    package struct Segment: Equatable, Sendable {
        package var range: Range<Int>
        package var box: CGRect
        package init(range: Range<Int>, box: CGRect) {
            self.range = range
            self.box = box
        }
    }
    package var segments: [Segment] = []

    // WHY: Vision readings carry one box per character. Picking a word, or cutting a line at an edge, needs whole words, and marks belong to none.
    package var wordSegments: [Segment] { Self.words(of: segments, in: text) }

    package static func words(of segments: [Segment], in text: String) -> [Segment] {
        var ranges: [Range<Int>] = [], cursor = text.startIndex, offset = 0
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { _, range, _, _ in
            let lower = offset + text.distance(from: cursor, to: range.lowerBound)
            offset = lower + text.distance(from: range.lowerBound, to: range.upperBound)
            cursor = range.upperBound
            ranges.append(lower..<offset)
        }
        var result: [Segment] = [], index = 0, last: Int?
        for segment in segments where !segment.box.isEmpty && !segment.range.isEmpty {
            // WHY: Boxes can come in the order they lie on screen, not in the order of the text.
            if index == ranges.count || ranges[index].lowerBound > segment.range.lowerBound { index = 0 }
            while index < ranges.count, ranges[index].upperBound <= segment.range.lowerBound { index += 1 }
            guard index < ranges.count, ranges[index].overlaps(segment.range) else { continue }
            if last == index {
                let joined = result.removeLast()
                result.append(Segment(range: joined.range.lowerBound..<max(joined.range.upperBound, segment.range.upperBound), box: joined.box.union(segment.box)))
            } else {
                result.append(segment)
                last = index
            }
        }
        return result
    }

    package init(text: String, box: CGRect, segments: [Segment]) {
        self.init(text: text, box: box)
        self.segments = segments
    }

    public init(text: String, box: CGRect) {
        self.text = text
        self.box = box
    }
}

public protocol ImageTextReading: Sendable {
    func lines(in image: CGImage) async throws -> [RecognizedLine]
}

@MainActor
public protocol TriggerMonitoring: AnyObject {
    func start(keys: HotkeyMap, handler: @escaping @MainActor (HotkeyEvent) -> Void) throws
    func stop()
}
