import AppKit
import GlossaCore
import Testing
@testable import GlossaCapture

// WHY: These borrow through SimulatedCopy, which keeps one watch for the whole process, so they join its serialized suite.
extension SimulatedCopyTests {
    @MainActor @Test func aLookupLeavesNoTraceWhileRealCopiesAroundItAreRecorded() async {
        let rig = ClipboardRig(); defer { rig.close() }
        var tick = 0, lateWrite: Int?
        func lookUp(_ answer: @escaping @MainActor () -> Void) async -> String? {
            tick = 0
            let target = CopyTarget(bundleID: "com.example.editor", pid: 7) { true }
            let text = await SimulatedCopy.copiedString(from: SystemPasteboard(rig.board), target: target, postCopy: answer, sleep: { _ in
                tick += 1
                if tick == lateWrite { rig.copy("borrowed") }
                rig.watcher.poll()
                await Task.yield()
            })
            await SimulatedCopy.idle()
            rig.watcher.poll()
            return text
        }
        // WHY: The user's copy is so fresh that the watcher has not looked yet when the lookup takes the clipboard.
        rig.copy("mine")
        #expect(await lookUp { rig.copy("borrowed") } == "borrowed")
        #expect(rig.texts == ["mine"] && rig.board.string(forType: .string) == "mine")
        lateWrite = 40
        #expect(await lookUp {} == nil)
        #expect(rig.texts == ["mine"] && rig.board.string(forType: .string) == "mine")
        #expect(await lookUp { rig.copy("newer", (ClipReader.source, Data("com.example.other".utf8))) } == nil)
        #expect(rig.texts == ["mine", "newer"] && !ClipboardLoan.isActive(on: rig.board.name))
    }

    @MainActor @Test func aPasteIntoAFieldLeavesNoTraceWhileANewerCopyIsRecorded() async {
        let rig = ClipboardRig(); defer { rig.close() }
        for copiesMeanwhile in [false, true] {
            rig.copy("mine")
            var time = ContinuousClock.now, tick = 0
            let result = await FieldWriter.post("translated", before: nil, readable: false, on: PasteOffer(rig.board), isReady: { true },
                                                postPaste: { _ = rig.board.string(forType: .string) }, value: { nil }, now: { time }, sleep: {
                time += $0
                tick += 1
                if copiesMeanwhile, tick == 3 { rig.copy("newer") }
                rig.watcher.poll()
            })
            rig.watcher.poll()
            #expect(result == .sent && !ClipboardLoan.isActive(on: rig.board.name))
            #expect(rig.board.string(forType: .string) == (copiesMeanwhile ? "newer" : "mine"))
        }
        #expect(rig.texts == ["mine", "mine", "newer"])
    }

    @MainActor @Test func aClipIsPastedOnceAndNeverInPlaceOfANewerCopy() async throws {
        let rig = ClipboardRig(); defer { rig.close() }
        var presses = 0
        func paster(isTrusted: Bool) -> ClipPaster {
            ClipPaster(rig.board, keyboard: .init(isTrusted: { isTrusted }, isFree: { true }, pressPaste: { presses += 1 }))
        }
        let untrusted = paster(isTrusted: false), paster = paster(isTrusted: true)
        let clip = [PasteboardItemSnapshot(representations: [.init(type: Kind.rtf.rawValue, data: Data("{\\rtf1 a}".utf8)), .init(type: Kind.string.rawValue, data: Data("a".utf8))])]
        #expect(paster.write([]) == nil)
        rig.copy("mine")
        let offered = try #require(untrusted.write(clip))
        #expect(await untrusted.paste(offered) == .copiedOnly && presses == 0)
        let first = try #require(paster.write(clip))
        #expect(first == rig.board.changeCount && rig.board.data(forType: .rtf) == clip[0].representations[0].data)
        // WHY: Two quick pastes. The first one must not press Command-V on what the second one wrote.
        let second = try #require(paster.write("b"))
        #expect(await paster.paste(first) == .failed && presses == 0)
        // WHY: The user switched apps while the clip was read. Command-V would land in the wrong one.
        #expect(await paster.paste(second, isStillThere: { false }) == .copiedOnly && presses == 0)
        #expect(await paster.paste(second) == .pasted && presses == 1)
        rig.watcher.poll()
        #expect(rig.texts == ["mine"])
        rig.copy("newer")
        #expect(await paster.paste(second) == .failed && presses == 1)
    }
}
