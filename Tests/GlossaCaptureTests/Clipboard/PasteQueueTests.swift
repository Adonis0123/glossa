import AppKit
import GlossaCore
import Testing
@testable import GlossaCapture

@MainActor
private final class QueueRig {
    let clipboard = ClipboardRig()
    var time: TimeInterval = 100
    private(set) lazy var queue = PasteQueue(paster: ClipPaster(clipboard.board, keyboard: .init(isTrusted: { false })), load: { id in
        id == 0 ? nil : [.init(representations: [.init(type: Kind.string.rawValue, data: Data("\(id)".utf8))])]
    }, clock: { [weak self] in self?.time ?? 0 }, watchesKeys: false)

    // WHY: What an app or another clipboard app sees. Only the first read reaches the queue, as on the real clipboard.
    func read() -> String? { clipboard.board.string(forType: .string) }

    // WHY: Clips load in a task of their own. The write shows that the next one is there, and reading it would count as a paste.
    func afterNextOffer(_ act: () -> Void) async {
        let before = clipboard.board.changeCount
        act()
        for _ in 0..<1000 where clipboard.board.changeCount == before { await Task.yield() }
        #expect(clipboard.board.changeCount > before)
    }

    func wait(_ seconds: TimeInterval) {
        time += seconds
        queue.step()
    }
}

@MainActor
@Suite struct PasteQueueTests {
    @Test func pastesInOrderEvenWhenAnotherAppReadsFirst() async {
        let rig = QueueRig(), queue = rig.queue; defer { rig.clipboard.close() }
        // WHY: Clip 0 was deleted from the history, which must not end the queue.
        await rig.afterNextOffer { queue.start([3, 0, 2, 1]); queue.reverse() }
        #expect(rig.read() == "1")
        rig.wait(60)
        #expect(queue.state?.current == 1)
        queue.userPasted(at: rig.time)
        rig.wait(0.4)
        #expect(queue.state?.current == 1 && rig.read() == "1")
        await rig.afterNextOffer { rig.wait(0.2) }
        #expect(queue.state?.current == 2)
        // WHY: The key press may be reported after the read it caused.
        let pressed = rig.time
        rig.time += 0.01
        #expect(rig.read() == "2")
        queue.userPasted(at: pressed)
        rig.wait(0.1)
        #expect(queue.state?.current == 2)
        await rig.afterNextOffer { rig.wait(0.15) }
        // WHY: Command-V in an app that takes no text leaves the clip waiting for the next one.
        queue.userPasted(at: rig.time)
        rig.wait(9)
        #expect(queue.state?.current == 3 && rig.read() == "3")
        rig.wait(1)
        #expect(queue.state?.current == 3)
        queue.userPasted(at: rig.time)
        rig.wait(0.6)
        rig.clipboard.watcher.poll()
        #expect(queue.state == nil && queue.isFinished && rig.clipboard.captures.isEmpty)
    }

    @Test func aLookupKeepsTheQueueAndANewCopyEndsIt() async {
        let rig = QueueRig(), queue = rig.queue, board = SystemPasteboard(rig.clipboard.board); defer { rig.clipboard.close() }
        await rig.afterNextOffer { queue.start([1, 2]) }
        let before = board.changeCount, items = board.snapshot() ?? []
        ClipboardLoan.begin(on: board.boardName)
        rig.clipboard.copy("borrowed")
        queue.step()
        ClipboardLoan.giveBack(items, from: before, to: board)
        ClipboardLoan.end(on: board.boardName)
        await rig.afterNextOffer { queue.step() }
        #expect(queue.state?.current == 1 && rig.read() == "1")
        rig.clipboard.copy("mine")
        queue.step()
        rig.clipboard.watcher.poll()
        #expect(queue.state == nil && !queue.isFinished && rig.read() == "mine" && rig.clipboard.texts == ["mine"])
    }
}
