import CoreGraphics
import Foundation

/// macOS permissions Glossa may need. Each feature names the one it is missing.
public enum Permission: String, Sendable, CaseIterable {
    case accessibility
    case screenRecording
}

public enum CaptureError: Error, Sendable, Equatable {
    case permissionDenied(Permission)
    /// Nothing readable under the pointer, nothing selected, or no text in the image.
    case noText
}

/// Reads the Source Text for Hover Translate: the sentence under a screen point.
/// Screen points use global display coordinates with the origin at the top-left of the main display.
public protocol PointerTextReading: Sendable {
    func sourceText(at point: CGPoint) async throws -> SourceText
}

/// Reads the Source Text for Selection Translate. Returns nil when nothing is selected.
/// Must leave the user's clipboard as it found it.
public protocol SelectionReading: Sendable {
    func selectedText() async throws -> SourceText?
}

/// Recognised text in an image, with each line's box in image coordinates (origin top-left, in pixels).
public struct RecognizedLine: Sendable, Equatable {
    public var text: String
    public var box: CGRect
    /// Character offsets keep Vision's indices independent of AppKit's UTF-16 storage.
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

/// Reads text out of an image for Image Translate.
public protocol ImageTextReading: Sendable {
    func lines(in image: CGImage) async throws -> [RecognizedLine]
}

/// What the user pressed.
public enum TriggerAction: Sendable, Equatable {
    /// Trigger Key: Selection Translate if there is a selection, else Hover Translate.
    case translate(at: CGPoint)
    /// Open the input editor at the pointer without reading a selection or the clipboard.
    case enterText(at: CGPoint)
    /// Image Shortcut: Image Translate of a region the user draws on the frozen screen.
    case translateImage
    case selectImageText
    case reopenLastCapture
}

/// Listens for the Trigger Key and the Image Shortcut system-wide.
@MainActor
public protocol TriggerMonitoring: AnyObject {
    /// Starts listening with the given keys; calls `handler` on the main actor for each press.
    func start(keys: TriggerKeys, handler: @escaping @MainActor (TriggerAction) -> Void) throws
    func stop()
}
