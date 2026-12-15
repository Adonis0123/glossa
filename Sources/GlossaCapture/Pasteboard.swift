import AppKit
import Foundation
import GlossaCore

/// One pasteboard item with every representation it carried, in order.
public struct PasteboardItemSnapshot: Sendable, Equatable {
    public var representations: [Representation]

    public struct Representation: Sendable, Equatable {
        public var type: String
        public var data: Data

        public init(type: String, data: Data) {
            self.type = type
            self.data = data
        }
    }

    public init(representations: [Representation]) {
        self.representations = representations
    }
}

@MainActor
public protocol PasteboardAccess: AnyObject {
    var changeCount: Int { get }
    /// Return nil if any representation is unreadable and exact restoration would be impossible.
    func snapshot() -> [PasteboardItemSnapshot]?
    /// Replaces the contents with exactly these items; an empty array clears the pasteboard.
    func restore(_ items: [PasteboardItemSnapshot])
    func string() -> String?
    func data(forType type: String) -> Data?
}

@MainActor
public final class SystemPasteboard: PasteboardAccess {
    private let pasteboard: NSPasteboard

    public init(_ pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    public var changeCount: Int { pasteboard.changeCount }

    public func snapshot() -> [PasteboardItemSnapshot]? {
        var items: [PasteboardItemSnapshot] = []
        for item in pasteboard.pasteboardItems ?? [] {
            var representations: [PasteboardItemSnapshot.Representation] = []
            for type in item.types {
                guard let data = item.data(forType: type) else { return nil }
                representations.append(.init(type: type.rawValue, data: data))
            }
            items.append(PasteboardItemSnapshot(representations: representations))
        }
        return items
    }

    public func restore(_ items: [PasteboardItemSnapshot]) {
        let representations = items.first?.representations ?? []
        let localImage = representations.contains { $0.type == NSPasteboard.PasteboardType.png.rawValue }
            && representations.contains { $0.type == "org.nspasteboard.source" && $0.data == Data(AppIdentity.bundleID.utf8) }
        if localImage { pasteboard.prepareForNewContents(with: .currentHostOnly) }
        else { pasteboard.clearContents() }
        guard !items.isEmpty else { return }
        let restored = items.map { snapshot in
            let item = NSPasteboardItem()
            for representation in snapshot.representations {
                item.setData(representation.data, forType: NSPasteboard.PasteboardType(representation.type))
            }
            return item
        }
        pasteboard.writeObjects(restored)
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
    var isStillFrontmost: () -> Bool

    static func frontmost() -> CopyTarget {
        let app = NSWorkspace.shared.frontmostApplication
        let pid = app?.processIdentifier
        return CopyTarget(bundleID: app?.bundleIdentifier) {
            pid != nil && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }
    }
}

// ADR-0004: Serialize the late-write watch with the next simulated Copy.
@MainActor
enum SimulatedCopy {
    static let timeout: Duration = .milliseconds(150)
    static let pollInterval: Duration = .milliseconds(10)
    static let lateWriteWindow: Duration = .seconds(1)

    private static var tail: Task<Void, Never>?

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
        await previous?.value

        let before = pasteboard.changeCount
        guard !Task.isCancelled, target.isStillFrontmost(), let original = pasteboard.snapshot(),
              pasteboard.changeCount == before, !Task.isCancelled, target.isStillFrontmost() else {
            finish.finish()
            return nil
        }
        postCopy()

        var waited: Duration = .zero
        while waited < timeout {
            await sleep(pollInterval)
            waited += pollInterval
            guard pasteboard.changeCount != before else { continue }
            defer { finish.finish() }
            guard isOurs(pasteboard, before: before, target: target) else { return nil }
            let text = isEmptySelectionCopy(pasteboard) ? nil : pasteboard.string()
            // WHY: A second write invalidates the read and must survive.
            guard pasteboard.changeCount == before + 1 else { return nil }
            pasteboard.restore(original)
            return text
        }

        Task { @MainActor in
            defer { finish.finish() }
            var watched: Duration = .zero
            while watched < lateWriteWindow {
                await sleep(pollInterval)
                watched += pollInterval
                guard pasteboard.changeCount != before else { continue }
                if isOurs(pasteboard, before: before, target: target), pasteboard.changeCount == before + 1 {
                    pasteboard.restore(original)
                }
                return
            }
        }
        return nil
    }

    static func idle() async {
        await tail?.value
    }

    static func isOurs(_ pasteboard: PasteboardAccess, before: Int, target: CopyTarget) -> Bool {
        guard pasteboard.changeCount == before + 1, target.isStillFrontmost() else { return false }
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
