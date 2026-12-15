import Foundation

public enum SourceOrigin: Sendable, Equatable {
    case hover
    case selection
    case image
}

public struct SourceText: Sendable, Equatable {
    public var text: String
    public var origin: SourceOrigin
    /// For Hover Translate: the word under the pointer, highlighted in the Result Popover.
    public var focusRange: Range<String.Index>?

    public init(text: String, origin: SourceOrigin, focusRange: Range<String.Index>? = nil) {
        self.text = text
        self.origin = origin
        self.focusRange = focusRange
    }

    public var focusWord: Substring? {
        focusRange.map { text[$0] }
    }
}
