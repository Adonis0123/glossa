import AppKit
import Foundation
import GlossaCore

@MainActor
public protocol PasteboardAccess: AnyObject {
    var changeCount: Int { get }
    var boardName: NSPasteboard.Name { get }
    /// Return nil if any representation is unreadable and exact restoration would be impossible.
    func snapshot() -> [PasteboardItemSnapshot]?
    /// Replaces the contents with exactly these items; an empty array clears the pasteboard.
    func restore(_ items: [PasteboardItemSnapshot])
    func string() -> String?
    func data(forType type: String) -> Data?
}

public extension PasteboardAccess {
    var boardName: NSPasteboard.Name { .general }
}

@MainActor
public final class SystemPasteboard: PasteboardAccess {
    private let pasteboard: NSPasteboard

    public init(_ pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    public var changeCount: Int { pasteboard.changeCount }
    public var boardName: NSPasteboard.Name { pasteboard.name }

    public func snapshot() -> [PasteboardItemSnapshot]? {
        guard let current = pasteboard.pasteboardItems else {
            // WHY: An empty clipboard returns an empty array. Nil is a failed read, and saving it would erase the user's copy.
            return nil
        }
        var items: [PasteboardItemSnapshot] = []
        for item in current {
            var representations: [PasteboardItemSnapshot.Representation] = []
            for type in item.types {
                guard let data = item.data(forType: type) else { return nil }
                representations.append(.init(type: type.rawValue, data: data))
            }
            items.append(PasteboardItemSnapshot(representations: representations))
        }
        return items
    }

    public func restore(_ items: [PasteboardItemSnapshot]) { write(items) }

    @discardableResult
    func write(_ items: [PasteboardItemSnapshot]) -> Bool {
        let representations = items.first?.representations ?? []
        let localImage = representations.contains { $0.type == NSPasteboard.PasteboardType.png.rawValue }
            && representations.contains { $0.type == "org.nspasteboard.source" && $0.data == Data(AppIdentity.bundleID.utf8) }
        if localImage { pasteboard.prepareForNewContents(with: .currentHostOnly) }
        else { pasteboard.clearContents() }
        guard !items.isEmpty else { return true }
        let restored = items.map { snapshot in
            let item = NSPasteboardItem()
            for representation in snapshot.representations {
                item.setData(representation.data, forType: NSPasteboard.PasteboardType(representation.type))
            }
            return item
        }
        return pasteboard.writeObjects(restored)
    }

    public func string() -> String? {
        pasteboard.string(forType: .string)
    }

    public func data(forType type: String) -> Data? {
        pasteboard.data(forType: NSPasteboard.PasteboardType(type))
    }
}

@MainActor
struct CopyTarget {
    var bundleID: String?
    var pid: pid_t?
    var isStillFrontmost: () -> Bool

    static func frontmost() -> CopyTarget {
        let app = NSWorkspace.shared.frontmostApplication
        let pid = app?.processIdentifier
        return CopyTarget(bundleID: app?.bundleIdentifier, pid: pid) {
            pid != nil && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }
    }
}

// WHY: Copies never overlap, but the next one in the same app takes over the late-write watch instead of waiting it out.
@MainActor
enum SimulatedCopy {
    static let timeout: Duration = .milliseconds(150)
    static let pollInterval: Duration = .milliseconds(10)
    static let lateWriteWindow: Duration = .seconds(1)

    private static var tail: Task<Void, Never>?
    private static var watch: (task: Task<Void, Never>, pid: pid_t?, before: Int, pending: [Duration])?

    static func copiedString(
        from pasteboard: PasteboardAccess,
        target: CopyTarget,
        timeout: Duration = timeout,
        pollInterval: Duration = pollInterval,
        lateWriteWindow: Duration = lateWriteWindow,
        postCopy: @escaping @MainActor () -> Void,
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) async -> String? {
        let previous = tail
        let (finished, finish) = AsyncStream<Never>.makeStream()
        tail = Task { for await _ in finished {} }
        defer { finish.finish() }
        await previous?.value
        if let watch, target.pid == nil || watch.pid != target.pid || watch.before != pasteboard.changeCount {
            await watch.task.value
        }

        let before = pasteboard.changeCount
        guard !Task.isCancelled, target.isStillFrontmost(), let original = pasteboard.snapshot(),
              pasteboard.changeCount == before, !Task.isCancelled, target.isStillFrontmost() else { return nil }
        let board = pasteboard.boardName
        ClipboardLoan.begin(on: board)
        defer { ClipboardLoan.end(on: board) }
        // WHY: Each unanswered Copy may write once until its own time runs out. Undo those writes, never a later user Copy.
        var pending = (watch?.pending ?? []) + [timeout + lateWriteWindow]
        watch?.task.cancel()
        watch = nil
        func watchForLateWrites(since before: Int) {
            guard !pending.isEmpty else { return }
            // WHY: A late write is borrowed text too, so this watch keeps a loan of its own.
            ClipboardLoan.begin(on: board)
            let task = Task { @MainActor in
                defer { ClipboardLoan.end(on: board) }
                defer { if !Task.isCancelled { watch = nil } }
                while !Task.isCancelled, let current = watch, !current.pending.isEmpty {
                    await sleep(pollInterval)
                    guard !Task.isCancelled else { return }
                    watch?.pending = elapsed(current.pending, by: pollInterval)
                    let writes = pasteboard.changeCount - current.before
                    guard writes != 0 else { continue }
                    guard isOurs(pasteboard, before: current.before, target: target, pending: current.pending.count) else { return }
                    guard pasteboard.changeCount == current.before + writes else { continue }
                    ClipboardLoan.giveBack(original, from: before, to: pasteboard)
                    watch?.before = pasteboard.changeCount
                    watch?.pending = current.pending.dropLast(writes)
                }
            }
            watch = (task, target.pid, before, pending)
        }
        postCopy()

        var waited: Duration = .zero
        while waited < timeout {
            await sleep(pollInterval)
            waited += pollInterval
            let open = pending
            pending = elapsed(pending, by: pollInterval)
            let writes = pasteboard.changeCount - before
            guard writes != 0 else { continue }
            guard isOurs(pasteboard, before: before, target: target, pending: open.count) else { return nil }
            let text = isEmptySelectionCopy(pasteboard) ? nil : pasteboard.string()
            // WHY: A write during the read may be another of our Copies or the user’s. Judge the new total again.
            guard pasteboard.changeCount == before + writes else { continue }
            ClipboardLoan.giveBack(original, from: before, to: pasteboard)
            // WHY: An earlier Copy that found nothing selected never answers, so credit the newest one.
            pending = elapsed(open.dropLast(writes), by: pollInterval)
            watchForLateWrites(since: pasteboard.changeCount)
            return text
        }

        watchForLateWrites(since: before)
        return nil
    }

    private static func elapsed(_ pending: [Duration], by interval: Duration) -> [Duration] {
        pending.map { $0 - interval }.filter { $0 > .zero }
    }

    // WHY: A paste borrows the clipboard too. Taking turns keeps either one from saving the other's text as the user's.
    static func exclusively<Result>(_ body: @MainActor () async -> Result) async -> Result {
        let previous = tail
        let (finished, finish) = AsyncStream<Never>.makeStream()
        tail = Task { for await _ in finished {} }
        defer { finish.finish() }
        await previous?.value
        await watch?.task.value
        return await body()
    }

    static func idle() async {
        await tail?.value
        await watch?.task.value
    }

    static func isOurs(_ pasteboard: PasteboardAccess, before: Int, target: CopyTarget, pending: Int = 1) -> Bool {
        guard (1...pending).contains(pasteboard.changeCount - before), target.isStillFrontmost() else { return false }
        guard let marker = pasteboard.data(forType: "org.nspasteboard.source") else { return true }
        guard let bundleID = target.bundleID else { return false }
        return String(decoding: marker, as: UTF8.self) == bundleID
    }

    // WHY: Monaco can copy a whole line for an empty selection. Chromium carries that flag in custom data.
    static func isEmptySelectionCopy(_ pasteboard: PasteboardAccess) -> Bool {
        guard let custom = pasteboard.data(forType: "org.chromium.web-custom-data"),
              let entry = ChromiumCustomData.entries(in: custom)["vscode-editor-data"],
              let json = try? JSONSerialization.jsonObject(with: Data(entry.utf8)) as? [String: Any] else { return false }
        return json["isFromEmptySelection"] as? Bool == true
    }
}

// WHY: Chromium prefixes UTF-16 strings with code-unit counts and pads them to four-byte boundaries.
enum ChromiumCustomData {
    static func entries(in data: Data) -> [String: String] {
        var reader = Reader(bytes: [UInt8](data))
        guard reader.uint32() != nil, let count = reader.uint32(), count < 10_000 else { return [:] }
        var entries: [String: String] = [:]
        for _ in 0..<count {
            guard let type = reader.string16(), let value = reader.string16() else { break }
            entries[type] = value
        }
        return entries
    }

    struct Reader {
        let bytes: [UInt8]
        var offset = 0

        mutating func uint32() -> UInt32? {
            guard offset + 4 <= bytes.count else { return nil }
            defer { offset += 4 }
            return bytes[offset..<offset + 4].reversed().reduce(0) { $0 << 8 | UInt32($1) }
        }

        mutating func string16() -> String? {
            guard let length = uint32().map(Int.init), length >= 0, offset + length * 2 <= bytes.count else { return nil }
            let units = stride(from: offset, to: offset + length * 2, by: 2).map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }
            offset += (length * 2 + 3) & ~3
            return String(decoding: units, as: UTF16.self)
        }
    }
}
