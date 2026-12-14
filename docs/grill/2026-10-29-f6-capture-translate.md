# Grill: f6-capture-translate

- Date: 2026-10-29
- Pairing: Interviewer Claude Code (host session) and Proxy Codex (headless, read-only, web on). Red-team was skipped because no decision is hard to reverse.
- Rounds: 2, stopped once the frontier was empty
- Duration: about 4 minutes of wall-clock time from the first Proxy call to closing
- Status: proposed (none of these decisions have been implemented)

## Plan

把 f6 的功能改一下，点击 f6 直接变成截图，截图之后直接按照原来的进行翻译，然后左右两边截图的内容可以选中复制，给我最好的代码架构和用户体验

## Decisions

| ID  | Question | Decision | Status | Reversibility | Evidence |
| --- | -------- | -------- | ------ | ------------- | -------- |
| Q1  | F6 behavior, plus clipboard and recent-screenshot paths | F6 always starts region capture. Delete `RecentScreenshot.swift` and its tests. Clipboard images use a new "Translate Clipboard Image" menu item and ⌘V in the image window. Drag-and-drop is out of scope this time | Decided | easy | `Sources/Glossa/AppDelegate.swift`, `Sources/Glossa/RecentScreenshot.swift`, `Sources/Glossa/MainMenu.swift` |
| Q2  | Capture mechanism | Use a frozen snapshot by capturing every display in memory first, displaying it for selection, and cropping from those same pixels. Show overlays only after the snapshot finishes, and remove the 120 ms sleep | Decided | easy | `Sources/Glossa/RegionPicker.swift`, `Sources/GlossaCapture/ScreenCapturer.swift`, [SCScreenshotManager](https://developer.apple.com/documentation/ScreenCaptureKit/SCScreenshotManager/captureImage%28contentFilter%3Aconfiguration%3AcompletionHandler%3A%29) |
| Q3  | Picker interactions | Drag a rectangle with a W×H pixel label. Esc or right-click cancels, selection stays on the display where the drag began, and releasing captures immediately. Keep the 4×4 pt minimum, with no window snapping, magnifier, annotation, or resize handles | Decided | easy | `Sources/Glossa/RegionPicker.swift` |
| Q4  | Making the right pane selectable | Keep the painted bitmap and Save Image. Place a transparent read-only `NSTextView` over each block using the renderer's layout, font, paragraph settings, and draw offsets. Support ⌘A and ⌘C at the pane level, copying the engine's string in `translatedText` order without running OCR on the rendered image | Decided | easy | `Sources/Glossa/TranslatedImageRenderer.swift`, `Sources/Glossa/ImageWindow.swift`, [NSTextView](https://developer.apple.com/documentation/appkit/nstextview) |
| Q5  | Cross-pane behaviour | Keep synced zoom and scroll without paired highlighting. Trigger Key translates only a left-pane selection, and when focus is in the right pane it triggers neither the previous left selection nor Hover Translate | Decided | easy | `Sources/Glossa/AppDelegate.swift`, `Sources/Glossa/ImageTranslation.swift` |
| Q6  | Glossary | Add Image Shortcut, redefine Image Translate and Image Text Copy, and update the `docs/spec.md` table along with scenarios 4–5 | Decided | easy | `GLOSSARY.md`, `docs/spec.md` |
| Q7  | Glossa's own windows during capture | Exclude Glossa's windows from the snapshot while leaving them in place. Load a successful capture into the existing image window via `load(_:)`, keep the previous image on cancel or failure, and release the snapshots afterwards | Decided | easy | `Sources/Glossa/ImageWindow.swift`, [WWDC22 ScreenCaptureKit](https://developer.apple.com/videos/play/wwdc2022/10156/) |
| Q8  | Screen Recording permission | Check via `environment.permissions` before taking the snapshot or showing the picker. If missing, show onboarding and request permission so the user can press F6 again after granting it. Capture still handles revoked permission | Decided | easy | `Sources/Glossa/AppEnvironment.swift`, `Sources/GlossaCapture/Permissions.swift` |
| Q9  | Code architecture | See Reasons → Q9 | Decided | easy | `AGENTS.md`, `Sources/Glossa/AppEnvironment.swift` |
| Q10 | Right-pane text layer details | Only `.translated` blocks are selectable, while pending blocks keep the spinner and failed blocks keep original pixels. Use an I-beam cursor over text, an arrow elsewhere, and the system selection colour. Show original hides the layer and clears the selection. Re-translation clears it and rebuilds block by block while preserving valid selections on completed blocks | Decided | easy | `Sources/Glossa/ImageWindow.swift`, `Sources/Glossa/ImageTranslation.swift` |
| Q11 | Clipboard entry with no image | Disable "Translate Clipboard Image" when the pasteboard has no image, refreshing state when the menu opens since the status menu sets `autoenablesItems = false` and `validateMenuItem` alone has no effect. Re-check on invocation. In the image window, ⌘V beeps when no image is present and loads through the same entry when one exists, without intercepting Paste in other windows | Decided | easy | `Sources/Glossa/AppDelegate.swift`, `Sources/Glossa/MainMenu.swift` |
| Q12 | F6 pressed again during capture | Ignore F6 during snapshot, picking, and delivery. Esc or right-click cancels and keeps the existing image window | Decided | easy | `Sources/Glossa/RegionPicker.swift` |
| Q13 | Picker visuals and latency | Each display renders its frozen image with the current 28% black dim and accent ring, redrawing the selection from the frozen image instead of punching through. W×H displays the final crop in pixels and stays on screen. Snapshots run concurrently, overlays and crosshair appear only when all succeed, and any failure ends the pick with a visible error | Decided | easy | `Sources/Glossa/RegionPicker.swift`, `Sources/Glossa/Theme.swift` |
| Q14 | User-visible wording | See Assumptions | Assumption | easy | `Sources/Glossa/Strings.swift` |
| Q15 | Decision record | Skip an ADR, record the decision in `docs/spec.md` and this log, and add a brief code comment explaining why the renderer's layout is shared | Decided | easy | `docs/adr/` |

## Reasons

### Q1 — F6 entry
- Reason: A separate menu item keeps clipboard images accessible without making F6 guess. Drag-and-drop is new scope, and the Paste menu item is not wired to image loading yet.
- Revisit if: the user requests drag-and-drop or removes the clipboard entry.

### Q2 — Frozen snapshot
- Reason: Selection and crop use the same pixels, so the overlay never enters the shot and nothing shifts between drag and capture. `screencapture -i` was rejected because it relies on a temp file or the user's clipboard. UNVERIFIED: displays are not captured at the exact same instant, so whether menus and hover states persist must be checked in a run.
- Revisit if: start-up delay or memory pressure appears during testing.

### Q3 — Picker scope
- Reason: Window hover-highlight and click-to-capture require occlusion and window-order handling outside this goal.
- Revisit if: the user wants whole-window capture, or dragging proves too difficult for the main workflow.

### Q4 — Right-pane text layer
- Reason: Running OCR on the rendered image could copy text that differs from the translation. Rect and font size alone do not align glyphs, so the layer reuses the renderer's font, paragraph settings, and offsets. UNVERIFIED: cross-block drag, zoom, and highlight must be verified in the running app.
- Revisit if: Chinese line breaks, mixed scripts, or overlapping blocks cannot be hit accurately. Copying wrong text is not an acceptable fallback.

### Q5 — Cross-pane behaviour
- Reason: Currently `handle(.translate)` falls through to Hover Translate when the image window has no left selection, so it must route by the active pane instead.
- Revisit if: the user wants right-pane text translated again or paired highlight.

### Q6 — Glossary
- Reason: Covers the new entry point and copying on both sides, and removes "without translating it" since it no longer applies.
- Revisit if: file import is added as another image source.

### Q7 — Own windows
- Reason: ScreenCaptureKit can exclude an app without moving or hiding windows, and `load(_:)` already cancels work on the old image.
- Revisit if: exclusion leaves blank areas, or the user wants to translate Glossa's own UI.

### Q8 — Permission first
- Reason: The user should not draw a region only to find out a permission is missing. An injectable permission interface makes both paths testable, and skipping auto-capture after a grant avoids capturing the wrong screen.
- Revisit if: macOS requires a relaunch after granting permission, in which case state that clearly.

### Q9 — Code architecture
- `GlossaCore`: the `ScreenSnapshot` value (display id, frame in global points, pixel size) and pure `RegionGeometry` (clamp to display, points → pixel crop rect). No window hit-testing in this round.
- `GlossaCapture`: filtered multi-display snapshot and pixel crop. Keep `capture(rect:)` for Hover Translate's OCR path.
- `AppEnvironment`: inject the snapshot service as a closure like `captureScreen` without adding a new protocol. If a protocol is added later, its input and output types must live in Core.
- `Glossa`: an `ImageCaptureFlow` owns the permission check, snapshot, pick, and delivery, staying busy from before the snapshot so repeated F6 presses cannot start two flows. `RegionPicker` keeps its async API and returns a display id and selection. Cancel and failure keep the old image, and failure is shown to the user.
- The renderer returns the bitmap and per-block layout together for the text layer to use. Stale selections clear on re-translate, Show original, and a new image.
- Tests (swift-testing): entry routing, permission, cancel, repeated F6, multi-display coordinates, mixed scale, and copy order. UI acceptance: selection in both panes, cross-block drag, ⌘A/⌘C, zoom, and image replacement.
- Reason: a Core protocol returning a Capture type would invert the dependency direction, and existing closures already support stubs.
- Revisit if: a second caller needs a shared snapshot protocol, or performance data changes the snapshot lifetime.

### Q10 – Q13
- Reasons are listed in the table. Revisit Q10 if system highlight hides bitmap text or incremental layout shifts selections, Q12 if the user wants a second F6 press to cancel, and Q13 if multi-display snapshots are slow or memory-heavy.

### Q15 — No ADR
- Reason: these are real trade-offs, but each can be reverted locally with no migration or dependency change. ADRs 0001 and 0002 remain untouched.
- Revisit if: the text layer becomes shared architecture, or capture introduces a persistent format or hard-to-remove dependency.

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
  - When Show original is on, a status note states that the right pane's original image is not selectable.

## Glossary and decision records

- Terms added to `GLOSSARY.md`: Image Shortcut. Redefined: Image Translate, Image Text Copy.
- Decision records written (status proposed): none (Q15).
- Not yet done: `docs/spec.md` updates from Q6 belong in the implementation change.
