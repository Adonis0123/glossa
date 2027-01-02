import AppKit
import GlossaCanvas
import GlossaCore

enum SnipOutput: Equatable, Sendable {
    case copy, save, quickSave, pin
    // WHY: The picture and the words about its numbers, for a chat with an AI. It saves a file, so only an explicit command starts it.
    case agent
    // WHY: The only outputs that open the text workspace. Of these, only translating may contact an engine.
    case text(ImagePurpose)
}

enum SnipResult: Sendable {
    // WHY: Leaving an annotated capture must not lose the work, so it can still join the history.
    case cancelled(keeping: CaptureHistoryRing.Entry?)
    // WHY: Re-pressing F1 archives any inked draft and immediately re-captures the live desktop.
    case resnip(keeping: CaptureHistoryRing.Entry?)
    case color(String)
    case pinColor(PixelSample, at: CGPoint)
    // WHY: Words selected on the frozen screen. Ink drawn beside them still joins the history.
    case copyText(String, keeping: CaptureHistoryRing.Entry?)
    // WHY: Only the selected words go to the engine, and only because the user pressed Translate.
    case translateText(String, at: CGPoint, keeping: CaptureHistoryRing.Entry?)
    case image(SnipOutput, CaptureHistoryRing.Entry)
}

// WHY: The pointer marks the pixel or the words just copied. A message beside it would cover the place the user is looking at.
enum SnipToast {
    @MainActor static func corner(near point: CGPoint) -> CGPoint {
        let visible = (NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main)?.visibleFrame
        return visible.map(corner(of:)) ?? point
    }

    // WHY: `CopyToast` looks the display up again from this point and keeps its panel inside. The exact edge already belongs to the next display.
    static func corner(of visible: CGRect) -> CGPoint { CGPoint(x: visible.maxX - 1, y: visible.minY + 1) }
}

struct SnipSession: Sendable {
    var frame: CaptureFrame
    var regions: RegionIndex
    // WHY: A capture of our own overlay shows its masks, but the apps below still name everything.
    var namesControls = true
    // WHY: A copy. The overlay steps through it, and only the coordinator writes the real one.
    var history: CaptureHistoryRing
    // WHY: The event tap wants an exact chord, so with Option holding the loupe open these keys arrive at the overlay instead.
    var hotkeys = HotkeyMap()
    // WHY: Handed over once, to the text window. Everything that shows words in place asks `liveText`.
    var text: FrozenText?
    // WHY: Reading starts shortly after the screen freezes, so words can be selected as soon as an area is chosen.
    var liveText: LiveText?
}

// WHY: Called off the main actor, because an Accessibility call can block until its timeout.
protocol RegionDetecting: Sendable {
    // WHY: Read together with the frozen frame, before any overlay covers the real windows.
    func regions(showing visible: Set<CGWindowID>) async -> RegionIndex
    // WHY: The overlay is already up here. Ask the window's own app, or the answer is the overlay.
    func elements(at point: CGPoint, in window: DetectedRegion) async -> [DetectedRegion]
    // WHY: What the app calls the control there, asked once for each number. Hovering never asks, because names cost more round trips.
    func subject(at point: CGPoint, in window: DetectedRegion) async -> NamedElement?
    // WHY: True only if the screen behind the overlay still looks like this part of the frozen picture.
    func stillShows(_ picture: CGImage, at frame: CGRect) async -> Bool
}

extension RegionDetecting {
    func subject(at point: CGPoint, in window: DetectedRegion) async -> NamedElement? { nil }
    func stillShows(_ picture: CGImage, at frame: CGRect) async -> Bool { true }
}

@MainActor
protocol SnipTextServing: AnyObject {
    // WHY: Local recognition only. It never contacts an engine.
    func lines(in image: CGImage) async throws -> [RecognizedLine]
    // WHY: A document for `.translate` sends its text to the chosen engine once started. Create one only when the user asks.
    func document(for crop: SnipTextCrop, purpose: ImagePurpose) -> ImageTranslation
}

struct EditorSource {
    var image: CGImage
    var frame: CGRect
}

// WHY: One editor with two hosts, the overlay before a pin exists and the pin after it.
@MainActor
protocol AnnotationEditing: AnyObject {
    // WHY: One view per source, in the same order. An area across two displays needs a view on each, and all of them edit one document.
    // Their `hitTest` returns nil wherever a press belongs to the host. Only the editor knows its ink, handles and selection.
    var views: [NSView] { get }
    var toolbar: NSView { get }
    // WHY: The overlay replaces them when the selection is resized. Ink stays where it was drawn.
    var sources: [EditorSource] { get set }
    var history: EditHistory<AnnotationDocument> { get }
    // WHY: Replaces the document as one undoable step, such as a new viewport.
    func apply(_ document: AnnotationDocument)
    var onChange: ((AnnotationDocument) -> Void)? { get set }
    var onOutput: ((SnipOutput) -> Void)? { get set }
    var hasTool: Bool { get }
    var isEditingText: Bool { get }
    var activeTool: AnnotateTool? { get }
    // WHY: The loupe must not cover a stroke that is under way.
    var isDrawing: Bool { get }
    // WHY: The colour the next stroke gets. Nil while nothing that has a colour is in hand.
    var activePenColor: InkColor? { get }
    // WHY: False means nothing took the colour, so the host must not claim it did.
    @discardableResult func setActivePenColor(_ color: InkColor) -> Bool
    // WHY: A right-click leaves one level at a time: the words being typed, then the selected shape, then the tool. False means none was open.
    func stepBack() -> Bool
    // WHY: The host asks first and handles the key itself when this returns false.
    func handleKey(_ event: NSEvent) -> Bool
    // WHY: Leaves one level, text before tool. False means nothing was open, so the host leaves its own level.
    func escape() -> Bool
    func commitText()
    // WHY: Call before the picture leaves the editor. A mask still being dragged already looks like a cover, so it must be one.
    func commitForOutput()
}

// WHY: Test doubles and simple editors have no tools of their own.
extension AnnotationEditing {
    var activeTool: AnnotateTool? { nil }
    var isDrawing: Bool { false }
    var activePenColor: InkColor? { nil }
    func setActivePenColor(_ color: InkColor) -> Bool { false }
    func stepBack() -> Bool {
        guard isEditingText else { return escape() }
        commitText()
        return true
    }
}

// WHY: A pin is one picture in one window.
extension AnnotationEditing {
    var view: NSView { views[0] }
    var source: EditorSource {
        get { sources[0] }
        set { sources = [newValue] }
    }
}

@MainActor
protocol SnipOverlayPresenting: AnyObject {
    // WHY: Call `tookKeyboard` once a window is key. Until then Escape belongs to the event tap.
    // Cancelling the task must close every window and return.
    func run(_ session: SnipSession, tookKeyboard: @escaping @MainActor () -> Void) async -> SnipResult
    // WHY: The overlay knows its state, so it decides whether a repeated shortcut cancels, pins or does nothing.
    func receive(_ action: HotkeyAction)
    func dismiss()
    #if DEBUG
    func preview(_ scene: String) -> NSWindow?
    #endif
}

// WHY: Test doubles that never open real overlay windows need no teardown step.
extension SnipOverlayPresenting {
    func dismiss() {}
}

// WHY: Pins live in memory only. Closing Glossa forgets them.
@MainActor
protocol PinBoarding: AnyObject {
    // WHY: Only the pins on screen. Captures keep these windows in the picture.
    var windowIDs: Set<CGWindowID> { get }
    var isEmpty: Bool { get }
    var areHidden: Bool { get }
    var hasClickThroughPins: Bool { get }
    // WHY: Call after any change to the values above. The event tap and the menu mirror them.
    var onChange: (() -> Void)? { get set }

    func add(_ item: PinnedItem)
    func add(_ item: PinnedItem, inPlace: Bool)
    // WHY: Only the board knows how large a swatch card is.
    func pinColor(_ color: InkColor, at point: CGPoint)
    // WHY: False means there was nothing to pin and nothing to restore.
    func pinClipboard(at point: CGPoint) async -> Bool
    // WHY: For something that is not on the clipboard now, such as an earlier clip. A private one never reaches an engine. False means it could not be shown.
    func pin(from board: NSPasteboard, at point: CGPoint, annotating: Bool, isPrivate: Bool) async -> Bool
    func toggleVisibility()
    func toggleClickThrough(at point: CGPoint)
    func makeAllClickable()
    func commitEditing()
    // WHY: Settings, theme or interface language changed.
    func refresh()
    func closeAll()
    #if DEBUG
    func preview(_ scene: String) -> NSWindow?
    #endif
}

// WHY: Test doubles and callers that do not request in-place handoff route through standard placement.
extension PinBoarding {
    func add(_ item: PinnedItem, inPlace: Bool) { add(item) }
    func pin(from board: NSPasteboard, at point: CGPoint, annotating: Bool, isPrivate: Bool) async -> Bool { false }
}

struct SnipServices {
    var detector: any RegionDetecting
    var text: any SnipTextServing
    var renderer: any AnnotationRendering
    var makeEditor: @MainActor (_ source: EditorSource, _ document: AnnotationDocument, _ outputs: [SnipOutput]) -> any AnnotationEditing
    // WHY: The only way out for pixels, so there is one clipboard writer and one place that writes files.
    var exporter: SnipExporter
    var pasteboard: NSPasteboard
    var preferences: @MainActor () -> CapturePreferences
    // WHY: Sends exactly these words to the chosen engine. The point is where the answer opens, from the top left of the main display.
    var translateText: @MainActor (_ text: String, _ point: CGPoint) -> Void = { _, _ in }
    // WHY: Intra-session drafts archived before re-dragging or right-clicking must join workspace history immediately.
    var rememberDraft: @MainActor (CaptureHistoryRing.Entry) -> Void = { _ in }
    // WHY: Persists non-secret tool presets across launches while keeping screen-sampled colours in memory only.
    var updateAnnotateStyles: @MainActor (AnnotateStylePreferences) -> Void = { _ in }
}
