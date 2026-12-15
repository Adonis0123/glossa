import Foundation
import Observation

/// The Result Popover's size, changed by dragging its corner and remembered across launches.
@MainActor
@Observable
final class PopoverSize {
    static let shared = make(input: false)
    static let input = make(input: true)

    private static func make(input: Bool) -> PopoverSize {
        #if DEBUG
        if PreviewSnapshots.isAutomated {
            return PopoverSize(defaults: nil, input: input)
        }
        #endif
        return PopoverSize(input: input)
    }
    static let widthRange: ClosedRange<CGFloat> = 320...900
    static let splitThreshold: CGFloat = 640
    static let translationHeightRange: ClosedRange<CGFloat> = 120...900
    static let widthKey = "popoverWidth"
    static let heightKey = "popoverTranslationHeight"
    static let fixedKey = "popoverHeightIsFixed"

    @ObservationIgnored private let defaults: UserDefaults?
    private let input: Bool
    private var storedWidth: String { input ? "inputWidth" : Self.widthKey }
    private var storedHeight: String { input ? "inputHeight" : Self.heightKey }
    private var widths: ClosedRange<CGFloat> { input ? Self.splitThreshold...1400 : Self.widthRange }
    var width: CGFloat { didSet { defaults?.set(Double(width), forKey: storedWidth) } }
    /// Maximum height of the translation area; longer translations scroll.
    var translationHeight: CGFloat { didSet { defaults?.set(Double(translationHeight), forKey: storedHeight) } }
    /// Once the user has dragged the height, the translation area keeps that height (short text leaves
    /// room, long text scrolls); before that it fits its text up to `translationHeight`.
    var heightIsFixed: Bool { didSet { if !input { defaults?.set(heightIsFixed, forKey: Self.fixedKey) } } }
    /// True while the user drags an edge of the panel.
    var isResizing = false

    init(defaults: UserDefaults? = .standard, input: Bool = false) {
        self.defaults = defaults
        self.input = input
        let width = defaults?.double(forKey: input ? "inputWidth" : Self.widthKey) ?? 0
        let height = defaults?.double(forKey: input ? "inputHeight" : Self.heightKey) ?? 0
        let widths = input ? Self.splitThreshold...1400 : Self.widthRange
        self.width = width > 0 ? widths.clamp(width) : (input ? 780 : PopoverView.width)
        self.translationHeight = height > 0 ? Self.translationHeightRange.clamp(height) : (input ? 152 : 280)
        self.heightIsFixed = input || defaults?.bool(forKey: Self.fixedKey) == true
    }

    /// Size after dragging the corner by `delta` from `start` (width, translation height), kept in range.
    func resize(from start: CGSize, by delta: CGSize) {
        width = widths.clamp(start.width + delta.width)
        if delta.height != 0 {
            translationHeight = Self.translationHeightRange.clamp(start.height + delta.height)
            heightIsFixed = true
        }
    }

    #if DEBUG
    func resetToDefaults() {
        width = input ? 780 : PopoverView.width
        translationHeight = input ? 152 : 280
        heightIsFixed = input
        isResizing = false
    }
    #endif
}

extension ClosedRange where Bound == CGFloat {
    func clamp(_ value: CGFloat) -> CGFloat { Swift.min(Swift.max(value, lowerBound), upperBound) }
}
