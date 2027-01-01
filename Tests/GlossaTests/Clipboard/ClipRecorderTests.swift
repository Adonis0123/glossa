import AppKit
import CoreGraphics
import Foundation
import GlossaCapture
import GlossaClipboard
import GlossaCore
import Synchronization
import Testing
@testable import Glossa

@MainActor
private final class RecorderRig {
    let board = NSPasteboard.withUniqueName()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("glossa-recorder-\(UUID().uuidString)")
    let status = ClipStatus()
    private(set) lazy var history = ClipStore(folder: folder, retention: .month)

    func recorder(reader: any ImageTextReading = HeldReader(), add: (@Sendable (ClipCapture) async throws -> Clip?)? = nil) -> ClipRecorder {
        ClipRecorder(status: status, history: history, watcher: ClipboardWatcher(board), reader: reader, add: add)
    }
    func copy(_ text: String) {
        board.clearContents()
        board.setString(text, forType: .string)
    }
    func copy(_ text: String, into recorder: ClipRecorder) async {
        copy(text)
        await recorder.settle()
    }
    func copyPicture() throws {
        let image = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
                                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        board.clearContents()
        board.setData(try #require(image.representation(using: .png, properties: [:])), forType: .png)
    }
    func previews(in store: ClipStore? = nil) async -> [String] { await (store ?? history).clips(matching: ClipQuery()).map(\.preview) }
    func close() {
        board.releaseGlobally()
        try? FileManager.default.removeItem(at: folder)
    }
}

// WHY: Recognition that takes as long as the test wants.
private final class HeldReader: ImageTextReading {
    private let state = Mutex((calls: 0, isHeld: false))
    var calls: Int { state.withLock { $0.calls } }
    init(isHeld: Bool = false) { state.withLock { $0.isHeld = isHeld } }
    func release() { state.withLock { $0.isHeld = false } }
    func lines(in image: CGImage) async throws -> [RecognizedLine] {
        state.withLock { $0.calls += 1 }
        while state.withLock({ $0.isHeld }) { try await Task.sleep(for: .milliseconds(2)) }
        return []
    }
}

private var recording: ClipboardPreferences {
    var preferences = ClipboardPreferences()
    preferences.isOn = true
    return preferences
}

private func textCapture(_ text: String, at date: Date = .now) -> ClipCapture {
    ClipCapture(kind: .text, items: [.init(representations: [.init(type: NSPasteboard.PasteboardType.string.rawValue, data: Data(text.utf8))])], text: text, date: date)
}

@MainActor
func eventually(_ done: () async -> Bool) async -> Bool {
    for _ in 0..<1000 {
        if await done() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return false
}

@MainActor
@Suite struct ClipRecorderTests {
    @Test func aCopyMadeRightBeforeOpeningOrQuittingIsKept() async {
        let rig = RecorderRig(), recorder = rig.recorder(); defer { rig.close() }
        recorder.apply(recording)
        await rig.copy("just now", into: recorder)
        #expect(await rig.previews() == ["just now"])
        recorder.stop()
        // WHY: What a quit leaves behind is what another launch finds.
        let copy = rig.folder.appendingPathExtension("copy")
        defer { try? FileManager.default.removeItem(at: copy) }
        try? FileManager.default.copyItem(at: rig.folder, to: copy)
        #expect(await rig.previews(in: ClipStore(folder: copy, retention: .month)) == ["just now"])
    }

    @Test func nothingIsKeptOrCreatedWhileTheHistoryIsOff() async {
        let rig = RecorderRig(), recorder = rig.recorder(); defer { rig.close() }
        recorder.apply(ClipboardPreferences())
        await rig.copy("private", into: recorder)
        #expect(!FileManager.default.fileExists(atPath: rig.folder.path) && rig.status.recording == .off)
        // WHY: Chosen while the store was closed. It must hold once the history is on.
        var preferences = ClipboardPreferences()
        preferences.retention = .week
        recorder.apply(preferences)
        preferences.isOn = true
        recorder.apply(preferences)
        _ = try? await rig.history.add(textCapture("old", at: .now.addingTimeInterval(-10 * 86_400)))
        await rig.copy("kept", into: recorder)
        recorder.apply(ClipboardPreferences())
        await rig.copy("private again", into: recorder)
        #expect(await rig.previews() == ["kept"])
    }

    // WHY: After a restart with the history off, nothing has opened the store yet. Each launch gets a copy, because the first store still holds the file.
    @Test func clearingReachesWhatAnEarlierSessionLeftAndNeverClaimsMore() async throws {
        let rig = RecorderRig(), files = FileManager.default; defer { rig.close() }
        var copies: [URL] = []
        defer { copies.forEach { try? files.removeItem(at: $0) } }
        func copy(_ folder: URL) throws -> URL {
            copies.append(rig.folder.appendingPathExtension("\(copies.count)"))
            try files.copyItem(at: folder, to: copies[copies.count - 1])
            return copies[copies.count - 1]
        }
        func relaunched(_ folder: URL) -> ClipRecorder {
            let recorder = ClipRecorder(status: rig.status, history: ClipStore(folder: folder, retention: .month), watcher: ClipboardWatcher(rig.board), reader: HeldReader())
            recorder.apply(ClipboardPreferences())
            return recorder
        }
        _ = try await rig.history.add(textCapture("old"))
        let first = try copy(rig.folder)
        #expect(await relaunched(first).expiring(under: .untilQuit) == 1)
        let locked = try copy(rig.folder), key = locked.appendingPathComponent("clips.key")
        try files.removeItem(at: key)
        try files.createDirectory(at: key, withIntermediateDirectories: false)
        #expect(await relaunched(locked).clear() == false)
        let cleared = try copy(rig.folder)
        #expect(await relaunched(cleared).clear())
        let after = try copy(cleared)
        #expect(await rig.previews(in: ClipStore(folder: after, retention: .month)).isEmpty)
    }

    @Test func aSlowPictureHoldsNothingBackAndIsReadOnce() async throws {
        let reader = HeldReader(isHeld: true), rig = RecorderRig(), recorder = rig.recorder(reader: reader); defer { rig.close() }
        recorder.apply(recording)
        try rig.copyPicture()
        await recorder.settle()
        #expect(await eventually { reader.calls == 1 })
        await rig.copy("later", into: recorder)
        #expect(await rig.history.clips(matching: ClipQuery()).map(\.kind) == [.text, .image])
        reader.release()
        #expect(await eventually { await rig.history.imagesAwaitingText(limit: 1).isEmpty })
        // WHY: A second picture starts the reader again. The first one, without words, must not come back with it.
        await rig.copy("between", into: recorder)
        #expect(reader.calls == 1)
    }

    @Test func aFailedWriteIsShownAndTheNextCopyIsKept() async {
        let rig = RecorderRig(), fails = Mutex(true); defer { rig.close() }
        let recorder = rig.recorder(add: { [history = rig.history] capture in
            if fails.withLock({ $0 }) { throw CocoaError(.fileWriteOutOfSpace) }
            return try await history.add(capture)
        })
        recorder.apply(recording)
        await rig.copy("lost", into: recorder)
        #expect(rig.status.problem != nil)
        fails.withLock { $0 = false }
        await rig.copy("next", into: recorder)
        #expect(await rig.previews() == ["next"] && rig.status.problem == nil)
    }

    @Test func anUnreadableOldHistoryStaysAnnouncedAfterTheNextCopy() async throws {
        let rig = RecorderRig(); defer { rig.close() }
        try FileManager.default.createDirectory(at: rig.folder, withIntermediateDirectories: true)
        try Data("not a database".utf8).write(to: rig.folder.appendingPathComponent("clips.db"))
        let recorder = rig.recorder()
        recorder.apply(recording)
        await rig.copy("new", into: recorder)
        #expect(await rig.previews() == ["new"] && rig.status.problem != nil)
    }

    @Test func aMissingClipStopsTheWholePaste() async throws {
        let rig = RecorderRig(); defer { rig.close() }
        let a = try #require(try await rig.history.add(textCapture("a"))), c = try #require(try await rig.history.add(textCapture("c")))
        let delivery = ClipDelivery(history: rig.history, paster: ClipPaster(rig.board))
        rig.copy("mine")
        for style in [ClipPasteStyle.original, .plain, .joined(separator: ", ")] {
            #expect(try await delivery.write([a.id, 999, c.id], style) == nil && rig.board.string(forType: .string) == "mine")
        }
        #expect(try await delivery.write([a.id, c.id], .joined(separator: ", ")) == rig.board.changeCount && rig.board.string(forType: .string) == "a, c")
    }

    @Test func aMissingFileStopsThePasteAndAMovedOneIsPastedFromItsNewPlace() async throws {
        let rig = RecorderRig(); defer { rig.close() }
        let desk = rig.folder.appending(path: "desk"), files = ["a.mov", "b.mov"].map { desk.appending(path: $0) }, moved = desk.appending(path: "moved.mov")
        try FileManager.default.createDirectory(at: desk, withIntermediateDirectories: true)
        for file in files { try Data("film".utf8).write(to: file) }
        let recorder = rig.recorder()
        var preferences = recording
        preferences.copiesPassingFiles = true
        recorder.apply(preferences)
        rig.board.clearContents()
        rig.board.writeObjects(files as [NSURL])
        await recorder.settle()
        let clip = try #require(await rig.history.clips(matching: ClipQuery()).first)
        // WHY: The test folder is a passing one, so both files get a copy. Quitting waits for it.
        #expect(await recorder.settleFiles())
        #expect(await rig.history.files(of: clip.id).allSatisfy { $0.copy != nil })
        try FileManager.default.moveItem(at: files[0], to: moved)
        try FileManager.default.removeItem(at: files[1])
        let delivery = ClipDelivery(history: rig.history, paster: ClipPaster(rig.board))
        #expect(try await delivery.write([clip.id], .original) != nil)
        #expect(rig.board.pasteboardItems?.compactMap { $0.string(forType: .fileURL) }.compactMap(URL.init(string:)).map(\.lastPathComponent) == ["moved.mov", "b.mov"])
        rig.copy("mine")
        try FileManager.default.removeItem(at: rig.folder.appending(path: "Files"))
        recorder.stop()
        await #expect(throws: ClipFilesGone(names: ["b.mov"])) { try await delivery.write([clip.id], .original) }
        #expect(rig.board.string(forType: .string) == "mine")
        // WHY: macOS would drop the address of a file Glossa may not read, and the paste would do nothing.
        try Data("film".utf8).write(to: files[1])
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: files[1].path)
        await #expect(throws: ClipFilesGone(names: ["b.mov"], isRefused: true)) { try await delivery.write([clip.id], .original) }
    }

    @Test func anUnlockIsAskedOnceEndsAfterAMinuteAndNeverOutlivesALock() async {
        var time: TimeInterval = 0, questions = 0, isWaiting = false
        let gate = ClipGate(ask: {
            questions += 1
            while isWaiting { await Task.yield() }
            return true
        }, now: { time })
        async let first = gate.open(), second = gate.open()
        #expect(await [first, second] == [true, true] && questions == 1)
        time = 59
        #expect(await gate.open() && questions == 1)
        time = 61
        isWaiting = true
        let late = Task { await gate.open() }
        while questions < 2 { await Task.yield() }
        let joined = Task { await gate.open() }
        for _ in 0..<20 { await Task.yield() }
        gate.close()
        isWaiting = false
        let answers = await [late.value, joined.value]
        #expect(answers == [false, false])
        #expect(await gate.open() && questions == 3)
    }
}
