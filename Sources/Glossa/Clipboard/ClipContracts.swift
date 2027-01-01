import AppKit
import GlossaCapture
import GlossaCore
import Observation

enum ClipRecording: Equatable {
    case off, on, paused
    // WHY: macOS can refuse clipboard reads for one app without telling anyone. The panel must say so.
    case needsAccess
}

// WHY: One place the panel, the settings page and the menu read. Only ClipboardService writes it.
@MainActor
@Observable
final class ClipStatus {
    var recording = ClipRecording.off
    var skipsNext = false
    var queue: PasteQueue.State?
    var usage = ClipUsage()
    // WHY: Set when a change to the history failed, such as a full disk. Nil once something succeeds.
    var problem: String?
}

enum ClipPasteStyle: Equatable {
    case original, plain
    // WHY: One clipboard write for several texts, in the order they were copied. Return joins with a line break. The action menu offers a space or a comma.
    case joined(separator: String)
}

// WHY: The panel decides what the user asked for. The service owns the clipboard, the queue, the engine and other windows.
@MainActor
struct ClipPanelActions {
    // WHY: These close the panel first. A paste needs the keyboard back in the app behind.
    var paste: (_ ids: [Clip.ID], _ style: ClipPasteStyle) -> Void = { _, _ in }
    var pasteText: (_ text: String) -> Void = { _ in }
    var startQueue: (_ ids: [Clip.ID]) -> Void = { _ in }
    var annotate: (Clip.ID) -> Void = { _ in }
    var pinToScreen: (Clip.ID) -> Void = { _ in }
    var openSettings: () -> Void = {}
    // WHY: Opens the library window on this item, or on a new one in this category.
    var openLibrary: (_ item: Clip.ID?, _ category: ClipCategory.ID?) -> Void = { _, _ in }
    // WHY: Opens the library on this category's page. Nil starts a new category.
    var editCategory: (_ category: ClipCategory.ID?, _ deleting: Bool) -> Void = { _, _ in }
    // WHY: These leave the panel open.
    // WHY: False when nothing reached the clipboard. The service has then said why.
    var copy: (_ ids: [Clip.ID], _ style: ClipPasteStyle) async -> Bool = { _, _ in true }
    var copyText: (_ text: String) -> Void = { _ in }
    // WHY: Sends exactly this text to the chosen engine, and only because the user asked.
    var translate: (_ text: String) -> AsyncThrowingStream<TranslationEvent, Error> = { _ in .init { $0.finish() } }
    // WHY: Nil when no AI engine is ready. Apple and Google Cloud can only translate.
    var assistant: () -> ClipAssistant? = { nil }
    // WHY: For suggestions nobody asked for. Nil unless the owner chose an AI as the engine.
    var suggester: () -> ClipAssistant? = { nil }
    // WHY: True once the owner passed Touch ID or typed the login password. It lasts 60 seconds and ends when the Mac locks or sleeps.
    var unlock: () async -> Bool = { false }
    var recognizeText: (Clip.ID) async -> String? = { _ in nil }
    // WHY: Turns file pictures on. macOS then asks once for each folder.
    var showFilePictures: () -> Void = {}
    var turnOn: () -> Void = {}
    // WHY: Turning the history on also takes its shortcut. The page that offers it says so first.
    var shortcutConflict: () -> String? = { nil }
    var setPaused: (Bool) -> Void = { _ in }
    var openAccessSettings: () -> Void = {}
}

@MainActor
struct ClipSettingsActions {
    var setPaused: (Bool) -> Void = { _ in }
    var openAccessSettings: () -> Void = {}
    var openShortcuts: () -> Void = {}
    // WHY: How many history clips this choice deletes, at once or, for `.untilQuit`, when Glossa quits. Nil when nobody can tell.
    var expiring: (ClipRetention) async -> Int? = { _ in nil }
    // WHY: False when something of it is still there.
    var clearHistory: () async -> Bool = { true }
    var openLibrary: () -> Void = {}
    var importFile: () -> Void = {}
    var exportFile: () -> Void = {}
    var refreshUsage: () -> Void = {}
}
