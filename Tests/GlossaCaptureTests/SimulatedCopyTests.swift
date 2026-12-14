import Foundation
import Testing
@testable import GlossaCapture

private let textType = "public.utf8-plain-text"

/// A pasteboard driven by a virtual clock: every poll advances one tick and runs what is scheduled for it.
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
        scheduled.removeValue(forKey: tick)?()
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
    var copyTarget: CopyTarget { let frontmost = frontmost; return CopyTarget(bundleID: "com.example.editor") { frontmost } }
}

/// Runs one simulated Copy whose ⌘C writes `text` at `tick` (as the target app), then waits for its late-write watch.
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

@MainActor @Test func copiedTextIsReturnedAndEveryItemTypeRestored() async {
    let pasteboard = FakePasteboard(richOriginal)
    #expect(await copy(pasteboard, at: 3) == "selected")
    #expect(pasteboard.items == richOriginal)
    #expect(pasteboard.log == ["post", "write selected", "restore"])
}

@MainActor @Test func nothingCopiedLeavesTheClipboardUntouched() async {
    let pasteboard = FakePasteboard(richOriginal)
    #expect(await copy(pasteboard, at: nil) == nil)
    #expect(pasteboard.items == richOriginal)
    #expect(pasteboard.log == ["post"])
    #expect(pasteboard.tick == 15 + 100)
}

@MainActor @Test func lateWriteAfterTheTimeoutIsUndone() async {
    let pasteboard = FakePasteboard(richOriginal)
    #expect(await copy(pasteboard, at: 40) == nil)
    #expect(pasteboard.items == richOriginal)
    #expect(pasteboard.log == ["post", "write selected", "restore"])
}

@MainActor @Test func writeAfterTheLateWindowIsLeftAlone() async {
    let pasteboard = FakePasteboard(richOriginal)
    #expect(await copy(pasteboard, at: 200) == nil)
    #expect(pasteboard.log == ["post"])
}

@MainActor @Test func userCopyFromAnotherAppDuringTheWaitIsNeitherReadNorOverwritten() async {
    let pasteboard = FakePasteboard(richOriginal)
    pasteboard.scheduled[2] = { pasteboard.write("user copy", source: "com.example.other") }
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

@MainActor @Test func lateWriteFromAnotherAppIsLeftAlone() async {
    let pasteboard = FakePasteboard(richOriginal)
    pasteboard.scheduled[40] = { pasteboard.write("user copy", source: "com.example.other") }
    #expect(await copy(pasteboard, at: nil) == nil)
    #expect(pasteboard.string() == "user copy")
}

@MainActor @Test func backToBackCopiesDoNotInterleave() async {
    let pasteboard = FakePasteboard(richOriginal)
    // The first ⌘C times out and lands late; the second must not post until that late write is undone.
    async let first = SimulatedCopy.copiedString(
        from: pasteboard, target: Target().copyTarget,
        postCopy: {
            pasteboard.log.append("post 1")
            pasteboard.scheduled[pasteboard.tick + 30] = { pasteboard.write("first", source: "com.example.editor") }
        },
        sleep: pasteboard.sleep)
    async let second = SimulatedCopy.copiedString(
        from: pasteboard, target: Target().copyTarget,
        postCopy: {
            pasteboard.log.append("post 2")
            pasteboard.scheduled[pasteboard.tick + 2] = { pasteboard.write("second", source: "com.example.editor") }
        },
        sleep: pasteboard.sleep)
    let results = await [first, second]
    await SimulatedCopy.idle()
    // `async let` does not fix which copy starts first; what matters is that one finishes
    // (including undoing its late write) before the other posts.
    let firstThenSecond = ["post 1", "write first", "restore", "post 2", "write second", "restore"]
    let secondThenFirst = ["post 2", "write second", "restore", "post 1", "write first", "restore"]
    #expect(pasteboard.log == firstThenSecond || pasteboard.log == secondThenFirst)
    #expect(results[1] == "second")
    if pasteboard.log == firstThenSecond { #expect(results[0] == nil) } // its ⌘C landed after the timeout
    #expect(pasteboard.items == richOriginal)
}

@MainActor @Test func unreadableSnapshotSkipsTheCopy() async {
    let pasteboard = FakePasteboard(richOriginal)
    pasteboard.canSnapshot = false
    #expect(await copy(pasteboard, at: 1) == nil)
    #expect(pasteboard.log.isEmpty)
}

@MainActor @Test func emptyClipboardIsRestoredEmpty() async {
    let pasteboard = FakePasteboard([])
    #expect(await copy(pasteboard, at: 1) == "selected")
    #expect(pasteboard.items.isEmpty)
}

@Test func selectionTextIsTrimmedAndBlankIsNil() {
    #expect(SelectionReader.sourceText("  Hello world \n")?.text == "Hello world")
    #expect(SelectionReader.sourceText("  Hello world \n")?.origin == .selection)
    #expect(SelectionReader.sourceText(" \n\t") == nil)
}

/// Builds Chromium's custom-data pickle.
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

@Test func chromiumCustomDataIsParsed() {
    let entries = ChromiumCustomData.entries(in: chromiumCustomData([("a", "odd"), ("vscode-editor-data", "{}")]))
    #expect(entries == ["a": "odd", "vscode-editor-data": "{}"])
    #expect(ChromiumCustomData.entries(in: Data([1, 2])) == [:])
}

@MainActor @Test func monacoEmptySelectionLineCopyIsIgnored() async {
    let pasteboard = FakePasteboard(richOriginal)
    pasteboard.scheduled[1] = { pasteboard.write("whole line", source: "com.example.editor", extra: monacoCopy(emptySelection: true)) }
    let text = await copy(pasteboard, at: nil)
    #expect(text == nil)
    #expect(pasteboard.items == richOriginal)
}

@MainActor @Test func monacoRealSelectionIsRead() async {
    let pasteboard = FakePasteboard([])
    pasteboard.scheduled[1] = { pasteboard.write("brown", source: "com.example.editor", extra: monacoCopy(emptySelection: false)) }
    let text = await copy(pasteboard, at: nil)
    #expect(text == "brown")
}

@MainActor @Test func aMarkedUserCopyIsNeverRestoredWhenSourceIsUnknown() async {
    let pasteboard = FakePasteboard(richOriginal)
    pasteboard.scheduled[18] = { pasteboard.write("manual", source: "example.translator") }
    #expect(await copy(pasteboard, at: nil, target: CopyTarget(bundleID: nil, isStillFrontmost: { true })) == nil)
    #expect(pasteboard.string() == "manual")
    #expect(!pasteboard.log.contains("restore"))
}

@MainActor @Test func cancelledCopyDoesNotSendTheKeystroke() async {
    let pasteboard = FakePasteboard(richOriginal)
    let task = Task { await copy(pasteboard, at: 2) }
    task.cancel()
    #expect(await task.value == nil)
    #expect(pasteboard.log.isEmpty)
    #expect(pasteboard.items == richOriginal)
}

@MainActor @Test func switchingAppsBeforePostingSkipsTheKeystroke() async {
    let pasteboard = FakePasteboard(richOriginal)
    #expect(await copy(pasteboard, at: 2, target: Target(frontmost: false).copyTarget) == nil)
    #expect(pasteboard.log.isEmpty)
}
