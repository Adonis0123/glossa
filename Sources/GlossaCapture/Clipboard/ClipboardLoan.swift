import AppKit
import GlossaCore

// WHY: Lookups and F8 borrow the clipboard and put it back. The history must record neither the borrowed text nor the return,
// so every borrower opens a loan first and returns the contents through it. Each pasteboard has its own ledger, because change counts are only unique within one.
@MainActor
public enum ClipboardLoan {
    private struct Ledger {
        var open = 0
        // WHY: Change counts that are no news, each with the count whose contents it holds. A returned clipboard still holds the earlier copy.
        var origins: [Int: Int] = [:]
        var beforeWrite: (@MainActor () -> Void)?
    }

    private static var ledgers: [NSPasteboard.Name: Ledger] = [:]

    public static var isActive: Bool { isActive(on: .general) }
    static func isActive(on board: NSPasteboard.Name) -> Bool { (ledgers[board]?.open ?? 0) > 0 }

    static func begin(on board: NSPasteboard.Name) {
        announceWrite(on: board)
        ledgers[board, default: Ledger()].open += 1
    }

    // WHY: Whatever is on the clipboard now and was not returned or noted belongs to the user, and the history records it.
    static func end(on board: NSPasteboard.Name) {
        let open = ledgers[board]?.open ?? 0
        ledgers[board]?.open = max(0, open - 1)
    }

    // WHY: A restore moves the count by exactly one. Reading the count afterwards instead could mistake a copy made at that moment for our own write.
    static func giveBack(_ items: [PasteboardItemSnapshot], from changeCount: Int, to pasteboard: PasteboardAccess) {
        let board = pasteboard.boardName, origin = origin(of: changeCount, on: board) ?? changeCount
        settle(pasteboard.changeCount + 1, holding: origin, on: board)
        pasteboard.restore(items)
    }

    // WHY: For writes that are no news to the history, such as pasting one of its own clips.
    public static func note(_ changeCount: Int, on board: NSPasteboard.Name = .general) { settle(changeCount, holding: changeCount, on: board) }

    static func isSettled(_ changeCount: Int, on board: NSPasteboard.Name) -> Bool { origin(of: changeCount, on: board) != nil }
    static func origin(of changeCount: Int, on board: NSPasteboard.Name) -> Int? { ledgers[board]?.origins[changeCount] }

    // WHY: The history polls, so a copy made just before Glossa writes would be replaced unseen. It gets one look first.
    static func announceWrite(on board: NSPasteboard.Name) {
        let look = ledgers[board]?.beforeWrite
        look?()
    }
    static func beforeWrite(on board: NSPasteboard.Name, _ look: (@MainActor () -> Void)?) {
        ledgers[board, default: Ledger()].beforeWrite = look
    }

    private static func settle(_ changeCount: Int, holding origin: Int, on board: NSPasteboard.Name) {
        var ledger = ledgers[board, default: Ledger()]
        ledger.origins[changeCount] = origin
        ledger.origins = ledger.origins.filter { $0.key > changeCount - 64 }
        ledgers[board] = ledger
    }
}
