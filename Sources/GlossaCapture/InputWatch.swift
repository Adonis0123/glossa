import AppKit

// WHY: Glossa sends keys too. Only those of the user mean that the field may hold an edit.
@MainActor
public final class InputWatch {
    private var monitor: Any?
    public private(set) var isUntouched = true

    public init() {
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != FieldWriter.ownEvent else { return }
            MainActor.assumeIsolated { self?.isUntouched = false }
        }
    }

    public func stop() {
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
    }

    // WHY: Editors keep tidying up after a paste. What the field holds counts until the user touches it, for two seconds at most.
    public func settle<Text: Sendable>(_ field: InputField, read: (InputField.Facts) -> Text?, commit: (Text) -> Void) async {
        var pending: Text?
        for _ in 0..<20 where !Task.isCancelled {
            // WHY: A key press arrives a moment after it happened, so a reading counts only once the next one is due.
            guard isUntouched else { break }
            if let pending { commit(pending) }
            pending = await field.current().flatMap { read($0.facts) }
            await FieldWriter.pause(.milliseconds(100))
        }
        stop()
    }
}
