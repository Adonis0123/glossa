# Grill: f6-capture-translate

- Date: 2026-10-29
- Pairing: Interviewer Claude Code (host session), Proxy Codex (headless, read-only, web on); Red-team skipped: no hard-to-reverse decision
- Rounds: 2; stopped because the frontier was empty
- Duration: about 4 minutes of wall-clock time between the first Proxy call and the close
- Status: proposed (no decision here has been implemented)

## Plan

把 f6 的功能改一下，点击 f6 直接变成截图，截图之后直接按照原来的进行翻译，然后左右两边截图的内容可以选中复制，给我最好的代码架构和用户体验

## Decisions

| ID  | Question | Decision | Status | Reversibility | Evidence |
| --- | -------- | -------- | ------ | ------------- | -------- |
| Q1  | What F6 does; where clipboard and recent-screenshot paths go | F6 always starts region capture. Delete `RecentScreenshot.swift` and its tests. Clipboard images: new menu item "Translate Clipboard Image" and ⌘V in the image window. No drag-and-drop this time | Decided | easy | `Sources/Glossa/AppDelegate.swift`; `Sources/Glossa/RecentScreenshot.swift`; `Sources/Glossa/MainMenu.swift` |
| Q2  | Capture mechanism | Frozen snapshot: capture every display in memory first, show it, select on it, crop from the same pixels. Overlays appear only after the snapshot. Drop the 120 ms sleep | Decided | easy | `Sources/Glossa/RegionPicker.swift`; `Sources/GlossaCapture/ScreenCapturer.swift`; [SCScreenshotManager](https://developer.apple.com/documentation/ScreenCaptureKit/SCScreenshotManager/captureImage%28contentFilter%3Aconfiguration%3AcompletionHandler%3A%29) |
| Q3  | Picker interactions | Drag a rectangle with a W×H pixel label; Esc or right-click cancels; selection stays on the display where the drag started; release captures at once; keep the 4×4 pt minimum. No window snapping, magnifier, annotation or resize handles | Decided | easy | `Sources/Glossa/RegionPicker.swift` |
| Q4  | Making the right pane selectable | Keep the painted bitmap (and Save Image). Lay a transparent read-only `NSTextView` per block over it, using the renderer's own layout, font, paragraph settings and draw offsets. ⌘A / ⌘C at pane level; copied text is the engine's string in `translatedText` order. No OCR of the rendered image | Decided | easy | `Sources/Glossa/TranslatedImageRenderer.swift`; `Sources/Glossa/ImageWindow.swift`; [NSTextView](https://developer.apple.com/documentation/appkit/nstextview) |
| Q5  | Cross-pane behaviour | Keep synced zoom and scroll. No paired highlight. Trigger Key translates only a left-pane selection; with focus in the right pane it triggers neither the old left selection nor Hover Translate | Decided | easy | `Sources/Glossa/AppDelegate.swift`; `Sources/Glossa/ImageTranslation.swift` |
| Q6  | Glossary | Add Image Shortcut; redefine Image Translate and Image Text Copy; update `docs/spec.md` table and scenarios 4–5 | Decided | easy | `GLOSSARY.md`; `docs/spec.md` |
| Q7  | Glossa's own windows during capture | Exclude Glossa's windows from the snapshot and leave them in place. A successful capture loads into the existing image window via `load(_:)`; cancel or failure keeps the old image. Free the snapshots afterwards | Decided | easy | `Sources/Glossa/ImageWindow.swift`; [WWDC22 ScreenCaptureKit](https://developer.apple.com/videos/play/wwdc2022/10156/) |
| Q8  | Screen Recording permission | Check through `environment.permissions` before snapshot and picker; if missing, show onboarding and request it; the user presses F6 again after granting. The capture still handles a revoked permission | Decided | easy | `Sources/Glossa/AppEnvironment.swift`; `Sources/GlossaCapture/Permissions.swift` |
| Q9  | Code architecture | See Reasons → Q9 | Decided | easy | `AGENTS.md`; `Sources/Glossa/AppEnvironment.swift` |
| Q10 | Right-pane text layer details | Only `.translated` blocks are selectable; pending keep the spinner, failed keep original pixels. I-beam over text, arrow elsewhere. System selection colour. Show original hides the layer and clears the selection; re-translation clears it and rebuilds block by block, keeping valid selections on blocks already done | Decided | easy | `Sources/Glossa/ImageWindow.swift`; `Sources/Glossa/ImageTranslation.swift` |
| Q11 | Clipboard entry with no image | Disable "Translate Clipboard Image" when the pasteboard has no image, updated when the menu opens (the status menu sets `autoenablesItems = false`, so `validateMenuItem` alone does nothing). Re-check when run. ⌘V in the image window beeps with no image, loads through the same entry with one; never steals Paste from other windows | Decided | easy | `Sources/Glossa/AppDelegate.swift`; `Sources/Glossa/MainMenu.swift` |
| Q12 | F6 pressed again during capture | Ignored during snapshot, picking and delivery; Esc or right-click cancels; cancel keeps the old image window | Decided | easy | `Sources/Glossa/RegionPicker.swift` |
| Q13 | Picker visuals and latency | Each display shows its frozen image with today's 28% black dim and accent ring; the selection is redrawn from the frozen image, not punched through. W×H shows the final crop in pixels, kept on screen. Snapshots taken concurrently; overlays and crosshair only when all succeed; any failure ends the pick with a visible error | Decided | easy | `Sources/Glossa/RegionPicker.swift`; `Sources/Glossa/Theme.swift` |
| Q14 | User-visible wording | See Assumptions | Assumption | easy | `Sources/Glossa/Strings.swift` |
| Q15 | Decision record | No ADR; record in `docs/spec.md` and this log; a short code comment on why the renderer's layout is shared | Decided | easy | `docs/adr/` |

## Reasons

### Q1 — F6 entry
- Reason: A separate menu item keeps clipboard images reachable without making F6 guess. Drag-and-drop is new scope; the Paste menu item is not wired to image loading yet.
- Revisit if: the user asks for drag-and-drop or drops the clipboard entry.

### Q2 — Frozen snapshot
- Reason: Selection and crop use the same pixels, so the overlay never leaks into the shot and nothing changes between drag and capture. `screencapture -i` was rejected: it goes through a temp file or the user's clipboard. UNVERIFIED: displays are not captured at the same instant; whether menus and hover states survive needs a run.
- Revisit if: start-up delay or memory pressure shows up in testing.

### Q3 — Picker scope
- Reason: Window hover-highlight and click-to-capture need occlusion and window-order handling that the goal does not require.
- Revisit if: the user wants whole-window capture, or dragging proves too hard for the main use.

### Q4 — Right-pane text layer
- Reason: OCR of the rendered image would copy text that can differ from the translation. Rect and font size alone do not align glyphs, so the layer reuses the renderer's font, paragraph settings and offsets. UNVERIFIED: cross-block drag, zoom and highlight must be checked in the running app.
- Revisit if: Chinese line breaks, mixed scripts or overlapping blocks cannot be hit accurately. Wrong copied text is not an acceptable fallback.

### Q5 — Cross-pane behaviour
- Reason: Today `handle(.translate)` falls through to Hover Translate when the image window has no left selection; it must route by the active pane instead.
- Revisit if: the user wants right-pane text translated again, or paired highlight.

### Q6 — Glossary
- Reason: Covers the new entry and copying on both sides, and removes "without translating it", which no longer holds.
- Revisit if: a file import becomes another image source.

### Q7 — Own windows
- Reason: ScreenCaptureKit can exclude an app without moving or hiding windows; `load(_:)` already stops work on the old image.
- Revisit if: exclusion leaves blank areas, or the user wants to translate Glossa's own UI.

### Q8 — Permission first
- Reason: The user should not draw a region only to learn a permission is missing. The injectable permission interface makes both paths testable, and not auto-capturing after a grant avoids grabbing the wrong screen.
- Revisit if: macOS requires a relaunch after granting; then say so.

### Q9 — Code architecture
- `GlossaCore`: the `ScreenSnapshot` value (display id, frame in global points, pixel size) and pure `RegionGeometry` (clamp to display, points → pixel crop rect). No window hit-testing this time.
- `GlossaCapture`: filtered multi-display snapshot and pixel crop. Keep `capture(rect:)` for Hover Translate's OCR path.
- `AppEnvironment`: inject the snapshot service as a closure like `captureScreen`; no new protocol. If one is added later, its input and output types must live in Core.
- `Glossa`: an `ImageCaptureFlow` owns permission check, snapshot, pick and delivery, and is busy from before the snapshot so repeated F6 cannot start two flows. `RegionPicker` keeps its async API and returns a display id and selection. Cancel and failure keep the old image; failure is visible.
- Renderer returns the bitmap and the per-block layout together; the text layer uses that result. Stale selections clear on re-translate, Show original and a new image.
- Tests (swift-testing): entry routing, permission, cancel, repeated F6, multi-display coordinates, mixed scale, copy order. UI acceptance: selection in both panes, cross-block drag, ⌘A/⌘C, zoom, image replacement.
- Reason: a Core protocol returning a Capture type would reverse the dependency direction; existing closures already allow stubs.
- Revisit if: a second caller needs a shared snapshot protocol, or performance data changes the snapshot lifetime.

### Q10 – Q13
- Reasons are in the table. Revisit Q10 if system highlight hides the bitmap text or incremental layout shifts selections; Q12 if the user wants F6 again to cancel; Q13 if multi-display snapshots are slow or memory-heavy.

### Q15 — No ADR
- Reason: real trade-offs, but each can be undone locally; no migration or dependency change. ADRs 0001 and 0002 are untouched.
- Revisit if: the text layer becomes shared architecture, or capture adds a persistent format or hard-to-remove dependency.

## Escalations

None.

## Assumptions

- Q14 wording (English, as in `Sources/Glossa/Strings.swift`):
  - Status menu: `Capture and Translate…` (was `Translate Image`) and new `Translate Clipboard Image`
  - Settings label: `Image Shortcut` (was `Image Translate`)
  - Onboarding: `Press F6 to capture part of the screen and translate it.`
  - Region hint: `Drag to select an area. Esc or right-click to cancel.`
  - Image window hint: `Select and copy original text on the left or translated text on the right. To translate a left-pane selection, press the Trigger Key or click Translate Selection.`
  - Live Text unavailable: `Original text selection is unavailable on this Mac. Translated text on the right can still be selected and copied.`
  - With Show original on, a status note says the right pane's original image is not selectable.

## Glossary and decision records

- Terms added to `GLOSSARY.md`: Image Shortcut. Redefined: Image Translate, Image Text Copy.
- Decision records written (status proposed): none (Q15).
- Not yet done: `docs/spec.md` updates from Q6 belong to the implementation change.
