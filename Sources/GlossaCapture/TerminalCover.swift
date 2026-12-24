import AppKit

// WHY: Reading a terminal selects all of it, which flashes. A still picture of the terminal hides that moment.
@MainActor
final class TerminalCover {
    private var window: NSWindow?

    static func place(over field: InputField) async -> TerminalCover {
        let cover = TerminalCover()
        guard let area = await field.terminalArea(), let image = try? await ScreenCapturer().capture(rect: area), !Task.isCancelled,
              let main = NSScreen.screens.first else { return cover }
        let frame = CGRect(x: area.minX, y: main.frame.height - area.maxY, width: area.width, height: area.height)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        view.layer?.contents = image
        view.layer?.contentsGravity = .resize
        window.contentView = view
        window.orderFrontRegardless()
        CATransaction.flush()
        cover.window = window
        // WHY: A picture that stays would hide a live terminal.
        Task { await cover.lift(after: .seconds(5)) }
        // WHY: The window server needs a frame to show the picture before the terminal changes behind it.
        await FieldWriter.pause(.milliseconds(20))
        return cover
    }

    // WHY: The terminal draws the last change a frame or two after the keys arrive.
    func lift(after delay: Duration = .milliseconds(60)) async {
        guard window != nil else { return }
        await FieldWriter.pause(delay)
        window?.orderOut(nil)
        window = nil
    }
}
