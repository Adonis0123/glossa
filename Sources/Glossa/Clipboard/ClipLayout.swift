import AppKit
import Observation
import SwiftUI

// WHY: The sizes the owner dragged. Only a drag or a reset writes them, so a small screen narrows what is shown without forgetting what was chosen.
@MainActor
@Observable
final class ClipLayout {
    enum Part: String, CaseIterable {
        case panelWidth, panelHeight, panelList, libraryWidth, libraryHeight, librarySidebar, libraryList

        static let panel: [Part] = [.panelWidth, .panelHeight, .panelList]
        static let library: [Part] = [.libraryWidth, .libraryHeight, .librarySidebar, .libraryList]
        fileprivate var key: String { "clipboardLayout." + rawValue }
    }

    static let shared = make()
    static let smallestPanel = CGSize(width: 560, height: 420)
    static let smallestLibrary = CGSize(width: 680, height: 480)
    // WHY: Below these a title or a line of text stops being readable.
    static let smallestList: CGFloat = 200
    static let smallestReading: CGFloat = 300
    static let sidebar: ClosedRange<CGFloat> = 140...280

    static func standard(_ part: Part) -> CGFloat {
        switch part {
        case .panelWidth: 820
        case .panelHeight: 600
        case .panelList: 300
        case .libraryWidth: 980
        case .libraryHeight: 640
        case .librarySidebar: 180
        case .libraryList: 270
        }
    }

    private var dragged: [Part: CGFloat]
    @ObservationIgnored private let defaults: UserDefaults?

    private static func make() -> ClipLayout {
        #if DEBUG
        if PreviewSnapshots.isAutomated { return ClipLayout(defaults: nil) }
        #endif
        return ClipLayout()
    }

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        dragged = Part.allCases.reduce(into: [:]) { sizes, part in
            let size = defaults?.double(forKey: part.key) ?? 0
            if size > 0, size.isFinite { sizes[part] = size }
        }
    }

    subscript(part: Part) -> CGFloat {
        get { dragged[part] ?? Self.standard(part) }
        set {
            dragged[part] = newValue.rounded()
            defaults?.set(Double(newValue.rounded()), forKey: part.key)
        }
    }

    // WHY: On a small screen the other side may be cut short. Only the side that moved was chosen.
    func remember(_ size: CGSize, insteadOf old: CGSize, as width: Part, _ height: Part) {
        if size.width != old.width { self[width] = size.width }
        if size.height != old.height { self[height] = size.height }
    }

    func isChanged(_ parts: [Part]) -> Bool { parts.contains { dragged[$0] != nil } }

    func reset(_ parts: [Part]) {
        for part in parts {
            dragged[part] = nil
            defaults?.removeObject(forKey: part.key)
        }
    }

    func panel(fitting space: CGSize) -> CGSize { fit(.panelWidth, .panelHeight, Self.smallestPanel, space) }
    func library(fitting space: CGSize) -> CGSize { fit(.libraryWidth, .libraryHeight, Self.smallestLibrary, space) }

    private func fit(_ width: Part, _ height: Part, _ smallest: CGSize, _ space: CGSize) -> CGSize {
        CGSize(width: min(max(self[width], smallest.width), space.width), height: min(max(self[height], smallest.height), space.height))
    }

    // WHY: The reading side keeps its room first. A list can scroll, while a line of text that is too short cannot be read at all.
    func panelLists(in width: CGFloat) -> ClosedRange<CGFloat> { Self.smallestList...max(Self.smallestList, width - Self.smallestReading) }
    func libraryLists(in width: CGFloat) -> ClosedRange<CGFloat> { Self.smallestList...max(Self.smallestList, width - sidebar(in: width) - Self.smallestReading) }
    func panelList(in width: CGFloat) -> CGFloat { panelLists(in: width).clamp(self[.panelList]) }
    func libraryList(in width: CGFloat) -> CGFloat { libraryLists(in: width).clamp(self[.libraryList]) }
    func sidebars(in width: CGFloat) -> ClosedRange<CGFloat> { Self.sidebar.lowerBound...Self.sidebar.clamp(width - Self.smallestList - Self.smallestReading) }
    func sidebar(in width: CGFloat) -> CGFloat { sidebars(in: width).clamp(self[.librarySidebar]) }
}

// WHY: An AppKit view, so the drag reaches the line itself and never a grip behind it that moves the whole window.
final class ClipDividerHandle: ClipGrabView {
    var width: CGFloat = 0
    var range: ClosedRange<CGFloat> = 0...0
    var changed: (CGFloat) -> Void = { _ in }
    var reset: () -> Void = {}
    var hovering: (Bool) -> Void = { _ in }
    private var start: (x: CGFloat, width: CGFloat)?

    override var zones: [(rect: NSRect, cursor: NSCursor)] { [(bounds, .columnResize(directions: directions))] }
    private var directions: NSHorizontalDirection.Set { width <= range.lowerBound ? .right : width >= range.upperBound ? .left : .all }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { start = nil; return reset() }
        start = (event.locationInWindow.x, width)
        hovering(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        changed(range.clamp(start.width + event.locationInWindow.x - start.x))
        window?.invalidateCursorRects(for: self)
    }

    override func mouseUp(with event: NSEvent) {
        start = nil
        hovering(bounds.contains(convert(event.locationInWindow, from: nil)))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        hovering(true)
    }

    override func mouseExited(with event: NSEvent) {
        guard start == nil else { return }
        super.mouseExited(with: event)
        hovering(false)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .splitter }
    override func accessibilityLabel() -> String? { UIStrings.text("Column width", "栏宽") }
    override func accessibilityValue() -> Any? { Int(width) }
    override func accessibilityPerformIncrement() -> Bool { changed(range.clamp(width + 20)); return true }
    override func accessibilityPerformDecrement() -> Bool { changed(range.clamp(width - 20)); return true }
}

struct ClipDivider: View {
    let width: CGFloat
    let range: ClosedRange<CGFloat>
    let changed: (CGFloat) -> Void
    let reset: () -> Void
    @ViewState private var isHovering = false
    // WHY: A line one point wide is hard to hit. More of the area lies after it, where the margin of the next column is empty. Before it, rows and a scroller begin.
    private static let before: CGFloat = 6
    private static let after: CGFloat = 10

    private struct Handle: NSViewRepresentable {
        let divider: ClipDivider
        let hovering: (Bool) -> Void

        func makeNSView(context: Context) -> ClipDividerHandle { ClipDividerHandle() }
        func updateNSView(_ view: ClipDividerHandle, context: Context) {
            (view.width, view.range, view.changed, view.reset, view.hovering) = (divider.width, divider.range, divider.changed, divider.reset, hovering)
        }
    }

    var body: some View {
        Rectangle().fill(isHovering ? Theme.ring : Theme.border)
            .frame(width: isHovering ? 3 : 1)
            // WHY: A bare line does not look as if it could be moved.
            .overlay { Capsule().fill(isHovering ? Theme.ring : Theme.mutedForeground.opacity(0.45)).frame(width: 4, height: 32) }
            .frame(width: 1)
            .overlay {
                Handle(divider: self) { isHovering = $0 }
                    .frame(width: Self.before + 1 + Self.after)
                    .offset(x: (Self.after - Self.before) / 2)
                    .help(UIStrings.text("Drag to resize. Double-click to reset.", "拖动调整宽度，双击恢复默认。"))
            }
            .zIndex(1)
    }
}
