import AppKit
import GlossaCore

public enum ClipPasteResult: Sendable, Equatable {
    case pasted
    // WHY: The clip is on the clipboard, but without Accessibility only the user can press Command-V.
    case copiedOnly
    case failed
}

@MainActor
public final class ClipPaster {
    // WHY: Everything that reaches outside this process, so a test never presses a key in the user's session.
    struct Keyboard {
        var isTrusted: @MainActor () -> Bool = { Permissions.isGranted(.accessibility) }
        var isFree: @MainActor () async -> Bool = { await FieldWriter.keysAreReleased() }
        var pressPaste: @MainActor () -> Void = { FieldWriter.postCommand(FieldWriter.keyCodeV) }
    }

    let pasteboard: NSPasteboard
    private let keyboard: Keyboard

    public convenience init(_ pasteboard: NSPasteboard = .general) { self.init(pasteboard, keyboard: Keyboard()) }

    init(_ pasteboard: NSPasteboard, keyboard: Keyboard) {
        self.pasteboard = pasteboard
        self.keyboard = keyboard
    }

    public var changeCount: Int { pasteboard.changeCount }

    // WHY: False once somebody copied something newer. A borrowed clipboard that came back still holds the same copy.
    public func isUnchanged(since changeCount: Int) -> Bool {
        let now = pasteboard.changeCount
        return now == changeCount || ClipboardLoan.origin(of: now, on: pasteboard.name) == changeCount
    }

    // WHY: Returns the change count of this write, or nil when it failed. The history ignores that change.
    @discardableResult public func write(_ items: [PasteboardItemSnapshot]) -> Int? {
        guard items.contains(where: { !$0.representations.isEmpty }) else { return nil }
        // WHY: The marker tells a pending simulated Copy that this write is not its answer.
        var items = items.map { item in PasteboardItemSnapshot(representations: item.representations.filter { $0.type != ClipReader.source.rawValue }) }
        items[0].representations.append(.init(type: ClipReader.source.rawValue, data: Data(AppIdentity.bundleID.utf8)))
        return publish { SystemPasteboard(pasteboard).write(items) }
    }

    @discardableResult public func write(_ text: String) -> Int? {
        guard !text.isEmpty else { return nil }
        return write([.init(representations: [.init(type: NSPasteboard.PasteboardType.string.rawValue, data: Data(text.utf8))])])
    }

    // WHY: Promises the data instead of handing it over, so `onRead` tells when some app asks for it.
    func offer(_ items: [PasteboardItemSnapshot], onRead: @escaping @MainActor () -> Void) -> Int? {
        let promised = items.filter { !$0.representations.isEmpty }.compactMap { snapshot -> NSPasteboardItem? in
            let item = NSPasteboardItem(), types = snapshot.representations.map { NSPasteboard.PasteboardType($0.type) }
            return item.setDataProvider(PromisedClip(snapshot, onRead: onRead), forTypes: types) ? item : nil
        }
        guard let first = promised.first, first.setString(AppIdentity.bundleID, forType: ClipReader.source),
              // WHY: Other clipboard apps leave a transient clip alone. Their early read would look like the paste.
              first.setString("", forType: .init("org.nspasteboard.TransientType")) else { return nil }
        return publish {
            // WHY: Offering it to other devices would also read it early.
            pasteboard.prepareForNewContents(with: .currentHostOnly)
            return pasteboard.writeObjects(promised)
        }
    }

    // WHY: Call after the panel has left the screen, so the app behind has the keyboard again. Takes what `write` returned, because another clip may be written while this one waits.
    // `isStillThere` tells whether the app the user came from is in front. Command-V goes to whatever is.
    public func paste(_ written: Int, isStillThere: @MainActor () -> Bool = { true }) async -> ClipPasteResult {
        guard keyboard.isTrusted() else { return .copiedOnly }
        return await SimulatedCopy.exclusively {
            // WHY: A modifier still held from the shortcut would turn Command-V into another command.
            guard await keyboard.isFree() else { return .copiedOnly }
            // WHY: The user may have copied something else while we waited. Pasting that would be a surprise.
            guard pasteboard.changeCount == written else { return .failed }
            guard isStillThere() else { return .copiedOnly }
            keyboard.pressPaste()
            return .pasted
        }
    }

    private func publish(_ write: () -> Bool) -> Int? {
        ClipboardLoan.announceWrite(on: pasteboard.name)
        let next = pasteboard.changeCount + 1
        ClipboardLoan.note(next, on: pasteboard.name)
        return write() && pasteboard.changeCount == next ? next : nil
    }
}

@MainActor
private final class PromisedClip: NSObject, NSPasteboardItemDataProvider {
    private let snapshot: PasteboardItemSnapshot
    private let onRead: @MainActor () -> Void

    init(_ snapshot: PasteboardItemSnapshot, onRead: @escaping @MainActor () -> Void) {
        self.snapshot = snapshot
        self.onRead = onRead
    }

    nonisolated func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        // WHY: AppKit asks on the main thread, where the promise was made.
        nonisolated(unsafe) let item = item
        MainActor.assumeIsolated {
            guard let data = snapshot.representations.first(where: { $0.type == type.rawValue })?.data else { return }
            item.setData(data, forType: type)
            onRead()
        }
    }
}
