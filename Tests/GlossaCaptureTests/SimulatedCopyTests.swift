import Foundation
import GlossaCore
import Testing
@testable import GlossaCapture

private let textType = "public.utf8-plain-text"

@MainActor
private final class FakePasteboard: PasteboardAccess {
    var items: [PasteboardItemSnapshot]
    var changeCount = 0
    var canSnapshot = true
    var tick = 0
    var scheduled: [Int: () -> Void] = [:]
    var log: [String] = []

    init(_ items: [PasteboardItemSnapshot]) { self.items = items }

    func snapshot() -> [PasteboardItemSnapshot]? { canSnapshot ? items : nil }
    func restore(_ items: [PasteboardItemSnapshot]) {
        self.items = items
        changeCount += 1
        log.append("restore")
    }
    func string() -> String? {
        data(forType: textType).flatMap { String(data: $0, encoding: .utf8) }
    }
    func data(forType type: String) -> Data? {
        items.first?.representations.first { $0.type == type }?.data
    }

    func write(_ text: String, source: String? = nil, extra: [PasteboardItemSnapshot.Representation] = []) {
        var representations: [PasteboardItemSnapshot.Representation] = [.init(type: textType, data: Data(text.utf8))]
        if let source { representations.append(.init(type: "org.nspasteboard.source", data: Data(source.utf8))) }
        items = [.init(representations: representations + extra)]
        changeCount += 1
        log.append("write \(text)")
    }

    func sleep(_: Duration) async {
        tick += 1
        scheduled.removeValue(forKey: tick)?(); await Task.yield()
    }
}

private let richOriginal: [PasteboardItemSnapshot] = [
    .init(representations: [
        .init(type: textType, data: Data("old".utf8)),
        .init(type: "public.rtf", data: Data("{\\rtf1 old}".utf8)),
        .init(type: "com.example.private", data: Data([0, 1, 2])),
    ]),
    .init(representations: [.init(type: "public.png", data: Data([0x89, 0x50, 0x4E, 0x47]))]),
    .init(representations: [
        .init(type: "public.file-url", data: Data("file:///tmp/photo.heic".utf8)),
        .init(type: "public.utf8-plain-text", data: Data("photo.heic".utf8)),
    ]),
]

@MainActor
private struct Target {
    var frontmost = true
    var copyTarget: CopyTarget { let frontmost = frontmost; return CopyTarget(bundleID: "com.example.editor", pid: 1) { frontmost } }
}

@MainActor
private func copy(
    _ pasteboard: FakePasteboard,
    writing text: String = "selected",
    at tick: Int?,
    target: CopyTarget = Target().copyTarget
) async -> String? {
    let result = await SimulatedCopy.copiedString(
        from: pasteboard, target: target,
        postCopy: {
            pasteboard.log.append("post")
            if let tick { pasteboard.scheduled[pasteboard.tick + tick] = { pasteboard.write(text, source: "com.example.editor") } }
        },
        sleep: pasteboard.sleep)
    await SimulatedCopy.idle()
    return result
}

private func chromiumCustomData(_ entries: [(String, String)]) -> Data {
    func uint32(_ value: Int) -> [UInt8] { withUnsafeBytes(of: UInt32(value).littleEndian, Array.init) }
    func string16(_ text: String) -> [UInt8] {
        let units = Array(text.utf16)
        var bytes = uint32(units.count) + units.flatMap { withUnsafeBytes(of: $0.littleEndian, Array.init) }
        while bytes.count % 4 != 0 { bytes.append(0) }
        return bytes
    }
    let payload = uint32(entries.count) + entries.flatMap { string16($0.0) + string16($0.1) }
    return Data(uint32(payload.count) + payload)
}

private func monacoCopy(emptySelection: Bool) -> [PasteboardItemSnapshot.Representation] {
    let json = #"{"version":1,"isFromEmptySelection":\#(emptySelection),"mode":null}"#
    return [.init(type: "org.chromium.web-custom-data", data: chromiumCustomData([("text/plain", "x"), ("vscode-editor-data", json)]))]
}

// WHY: SimulatedCopy keeps one watch for the one real clipboard, so parallel tests would take over each other’s.
@Suite(.serialized) struct SimulatedCopyTests {
@MainActor @Test func copiedTextIsReturnedAndEveryItemTypeRestored() async {
    let pasteboard = FakePasteboard(richOriginal)
    let text = "  selected "
    let selection = await copy(pasteboard, writing: text, at: 3)
    #expect(selection.flatMap(SelectionReader.sourceText) == SourceText(text: "selected", origin: .selection))
    #expect(SelectionReader.sourceText(" \n\t") == nil)
    #expect(pasteboard.items == richOriginal)
    #expect(pasteboard.log == ["post", "write \(text)", "restore"])
}

@MainActor @Test(arguments: [2, 40])
func anotherAppsCopyIsPreservedBeforeAndAfterTimeout(tick: Int) async {
    let pasteboard = FakePasteboard(richOriginal)
    pasteboard.scheduled[tick] = { pasteboard.write("user copy", source: "com.example.other") }
    #expect(await copy(pasteboard, at: nil) == nil)
    #expect(pasteboard.string() == "user copy")
    #expect(!pasteboard.log.contains("restore"))
}

@MainActor @Test func copyAfterTheUserSwitchedAppsIsNeitherReadNorOverwritten() async {
    let pasteboard = FakePasteboard(richOriginal)
    let target = CopyTarget(bundleID: "com.example.editor") { pasteboard.tick < 2 }
    #expect(await copy(pasteboard, writing: "user copy", at: 2, target: target) == nil)
    #expect(pasteboard.string() == "user copy")
    #expect(!pasteboard.log.contains("restore"))
}

@MainActor @Test func secondWriteDuringTheWaitLeavesTheNewerContent() async {
    let pasteboard = FakePasteboard(richOriginal)
    pasteboard.scheduled[2] = {
        pasteboard.write("selected", source: "com.example.editor")
        pasteboard.write("user copy")
    }
    #expect(await copy(pasteboard, at: nil) == nil)
    #expect(pasteboard.string() == "user copy")
    #expect(!pasteboard.log.contains("restore"))
}

@MainActor @Test func repeatedCopiesStartAtOnceAndEveryLateWriteIsUndone() async {
    // WHY: Presses poll in ticks 1–15, 16–31 and 32–47. A stalled app can answer several Copies within one tick.
    let cases: [(writes: [Int], read: [String?])] = [
        ([20, 90], [nil, "selected", nil]), ([60, 70, 80], [nil, nil, nil]), ([60, 60, 60], [nil, nil, nil]), ([38, 38, 70], [nil, nil, "selected"])
    ]
    for (writes, read) in cases {
        let pasteboard = FakePasteboard(richOriginal)
        for (tick, group) in Dictionary(grouping: writes, by: { $0 }) {
            pasteboard.scheduled[tick] = { for _ in group { pasteboard.write("selected", source: "com.example.editor") } }
        }
        var results: [String?] = [], posted: [Int] = []
        for _ in 0..<3 {
            results.append(await SimulatedCopy.copiedString(from: pasteboard, target: Target().copyTarget,
                                                            postCopy: { posted.append(pasteboard.tick) }, sleep: pasteboard.sleep))
        }
        await SimulatedCopy.idle()
        #expect(results == read && pasteboard.items == richOriginal && pasteboard.scheduled.isEmpty, "\(writes)")
        #expect(posted.count == 3 && posted.allSatisfy { $0 < 40 })
    }
    let pasteboard = FakePasteboard(richOriginal)
    #expect(await SimulatedCopy.copiedString(from: pasteboard, target: Target().copyTarget, postCopy: {}, sleep: pasteboard.sleep) == nil)
    while pasteboard.tick < 90 { await Task.yield() }
    pasteboard.scheduled = [94: { pasteboard.write("selected", source: "com.example.editor") }, 150: { pasteboard.write("user copy", source: "com.example.editor") }]
    #expect(await copy(pasteboard, at: nil) == "selected" && pasteboard.items == richOriginal && pasteboard.scheduled.count == 1)
}

@MainActor @Test func monacoEmptySelectionLineCopyIsIgnored() async {
    let pasteboard = FakePasteboard(richOriginal)
    pasteboard.scheduled[1] = { pasteboard.write("whole line", source: "com.example.editor", extra: monacoCopy(emptySelection: true)) }
    #expect(await copy(pasteboard, at: nil) == nil && pasteboard.items == richOriginal)
    #expect(ChromiumCustomData.entries(in: Data([1, 2])).isEmpty)
}

@MainActor @Test func monacoRealSelectionIsRead() async {
    let pasteboard = FakePasteboard([])
    pasteboard.scheduled[1] = { pasteboard.write("brown", source: "com.example.editor", extra: monacoCopy(emptySelection: false)) }
    #expect(await copy(pasteboard, at: nil) == "brown" && pasteboard.items.isEmpty)
}

@MainActor @Test func aMarkedUserCopyIsNeverRestoredWhenSourceIsUnknown() async {
    let pasteboard = FakePasteboard(richOriginal)
    pasteboard.scheduled[18] = { pasteboard.write("manual", source: "example.translator") }
    #expect(await copy(pasteboard, at: nil, target: CopyTarget(bundleID: nil, isStillFrontmost: { true })) == nil)
    #expect(pasteboard.string() == "manual")
    #expect(!pasteboard.log.contains("restore"))
}

@MainActor @Test func onlyAnActiveTargetWithARestorableClipboardCanReceiveCopy() async {
    let pasteboard = FakePasteboard(richOriginal)
    let task = Task { await copy(pasteboard, at: 2) }
    task.cancel()
    #expect(await task.value == nil)
    #expect(await copy(pasteboard, at: 2, target: Target(frontmost: false).copyTarget) == nil)
    #expect(pasteboard.log.isEmpty)
    #expect(pasteboard.items == richOriginal)
    pasteboard.canSnapshot = false
    #expect(await copy(pasteboard, at: 1) == nil)
    #expect(pasteboard.log.isEmpty)
}
}
