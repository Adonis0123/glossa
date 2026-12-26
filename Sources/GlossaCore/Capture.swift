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

public enum TriggerAction: Sendable, Equatable {
    /// Trigger Key: Selection Translate if there is a selection, else Hover Translate.
    case translate(at: CGPoint)
    /// Open the input editor at the pointer without reading a selection or the clipboard.
    case enterText(at: CGPoint)
    case replaceText(at: CGPoint)
    /// Image Shortcut: Image Translate of a region the user draws on the frozen screen.
    case translateImage
    case selectImageText
    case reopenLastCapture
}

@MainActor
public protocol TriggerMonitoring: AnyObject {
    func start(keys: TriggerKeys, handler: @escaping @MainActor (TriggerAction) -> Void) throws
    func stop()
}
