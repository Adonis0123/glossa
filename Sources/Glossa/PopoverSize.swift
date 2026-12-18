import Foundation
import Observation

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
    static let splitThreshold: CGFloat = 640
    static let widthKey = "popoverWidth"
    static let heightKey = "popoverTranslationHeight"
    static let fixedKey = "popoverHeightIsFixed"

    @ObservationIgnored private let defaults: UserDefaults?
    private let input: Bool
    private var storedWidth: String { input ? "inputWidth" : Self.widthKey }
    private var storedHeight: String { input ? "inputHeight" : Self.heightKey }
    private var minimumWidth: CGFloat { input ? 380 : 320 }
    private var customWidth: Bool
    var visibleSize = CGSize(width: 1400, height: 1024)
    var width: CGFloat {
        didSet {
            customWidth = true
            defaults?.set(Double(width), forKey: storedWidth)
        }
    }
    var translationHeight: CGFloat { didSet { defaults?.set(Double(translationHeight), forKey: storedHeight) } }
    // WHY: A width-only drag must leave the height free to fit the text.
    var heightIsFixed: Bool { didSet { if !input { defaults?.set(heightIsFixed, forKey: Self.fixedKey) } } }
    var isResizing = false

    init(defaults: UserDefaults? = .standard, input: Bool = false) {
        self.defaults = defaults
        self.input = input
        let width = defaults?.double(forKey: input ? "inputWidth" : Self.widthKey) ?? 0
        let height = defaults?.double(forKey: input ? "inputHeight" : Self.heightKey) ?? 0
        self.customWidth = width > 0
        self.width = width > 0 ? max(input ? 380 : 320, width) : (input ? 780 : PopoverView.width)
        self.translationHeight = height > 0 ? max(120, height) : (input ? 152 : 280)
        self.heightIsFixed = input || defaults?.bool(forKey: Self.fixedKey) == true
    }

    // WHY: Long lookups and a smaller monitor must never overwrite the user's preferred size.
    func panelWidth(for text: String) -> CGFloat {
        let wide = !input && !customWidth && text.utf16.prefix(201).count > 200
        return min(wide ? 760 : width, visibleSize.width)
    }

    func maximumHeight(width: CGFloat) -> CGFloat {
        if width >= Self.splitThreshold { return max(120, visibleSize.height - 172) }
        if input { return max(120, (visibleSize.height - 248) / 2) }
        return max(120, visibleSize.height - 384)
    }

    func resize(from start: CGSize, by delta: CGSize) {
        if delta.width != 0 {
            width = min(visibleSize.width, max(minimumWidth, start.width + delta.width))
        }
        if delta.height != 0 {
            let width = delta.width == 0 ? start.width : self.width
            let rows: CGFloat = input && width < Self.splitThreshold ? 2 : 1
            translationHeight = (120...maximumHeight(width: width)).clamp(start.height + delta.height / rows)
            heightIsFixed = true
        }
    }

    #if DEBUG
    func resetToDefaults() {
        width = input ? 780 : PopoverView.width
        customWidth = false
        translationHeight = input ? 152 : 280
        heightIsFixed = input
        isResizing = false
    }
    #endif
}

extension ClosedRange where Bound == CGFloat {
    func clamp(_ value: CGFloat) -> CGFloat { Swift.min(Swift.max(value, lowerBound), upperBound) }
}
