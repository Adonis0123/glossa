# Glossa v1 spec (Windows)

Terminology follows `../../GLOSSARY.md`. Architectural trade-offs are recorded in `../adr/`, especially [ADR 0001](../adr/0001-native-per-platform.md), [ADR 0002](../adr/0002-engines-use-only-the-users-own-officially-permitted-access.md), [ADR 0004](../adr/0004-protect-newer-clipboard-writes.md), and [ADR 0006](../adr/0006-shared-contracts-and-independent-platforms.md).

## Scope

- Requires Windows 10 22H2 or Windows 11 (x64), built on **C# / .NET 10 + WPF** with `PerMonitorV2` DPI awareness. Glossa runs as a system-tray utility with no taskbar clutter when idle, enforcing single-instance startup via a named Win32 mutex (duplicate launches activate the running instance).
- Licensed under GPL-3.0. The Windows release workflow builds on `win-vX.Y.Z` tags. Publishing requires `WINDOWS_RELEASE_ENABLED=1`. Windows releases leave the macOS latest release link intact. Local builds are unsigned and require manual updates.
- Glossa collects no telemetry, writes no translation or screenshot history to disk, and routes no user data through Glossa-hosted servers. Secrets are encrypted with Windows DPAPI (`DataProtectionScope.CurrentUser` + application entropy) in `%LOCALAPPDATA%\Glossa\secrets.dat`, while non-secret preferences live in `%LOCALAPPDATA%\Glossa\settings.json`. Screenshot OCR runs locally on the PC.

## Installation and first translation

- `windows/scripts/pack.ps1` uses the .NET 10 SDK to publish a self-contained x64 app and run the matching Velopack CLI from the project reference. The installer, portable ZIP and full package share one staging directory. `assets.win.json` references their final names. `SHA256SUMS-windows.txt` covers the six release files, excluding itself.
- `Glossa-win-Setup.exe` declares the [VC++ x64 dependency](https://docs.velopack.io/packaging/bootstrapping) for ONNX Runtime. The app installs in `%LOCALAPPDATA%\GlossaApp` with a desktop and a Start menu shortcut. The portable ZIP launches from its top-level `Glossa.exe`. Neither distribution includes language models or settings. Both use the same per-user data directory, `%LOCALAPPDATA%\Glossa`.
- On first interactive launch, show the Setup Guide. On subsequent launches, return to it if Offline Translation is the preferred engine and cannot translate yet. Respect explicit window requests and silent login. The guide and Settings share language preferences and one [offline setup session](../architecture/2026-12-17-windows-offline-setup.md).
- Download only after a user action. Fetch the two translation directions first (232.2 MB), then the optional enhanced OCR assets (21.4 MB). Validate expected sizes and SHA-256 digests before replacing files. Reuse verified files on retry. Closing either window leaves the operation running. Explicit cancellation or app exit stops it. Report missing native dependencies separately, with a link to Microsoft support.
- The practice ticket works without models. The guide's fixed trial always uses the local engine with no cache or fallback. A visible, unchanged offline draft that failed due to missing models can resume when translation becomes available. Do not resubmit to a remote engine. OCR failure leaves text translation usable.

## Ways to translate and global shortcuts

| Feature | Entry | Behavior |
|---|---|---|
| Hover Translate | Trigger Key (`F5`) while the pointer hovers over text | Translates the sentence under the pointer and highlights the focused word. Queries UI Automation (`ElementFromPoint` → `TextPattern.RangeFromPoint`) first, with a single 60 ms accessibility warmup retry for Chromium/Electron (`Chrome_WidgetWin_1`) windows, then falls back to a DPI-scaled pointer crop with local OCR. |
| Selection Translate | Trigger Key (`F5`) with text selected | Reads active selection via UIA `TextPattern.GetSelection()` first. When unavailable, performs a lossless `Ctrl+C` fallback guarded by `GetClipboardSequenceNumber()` and Windows clipboard-history exclusion markers. |
| Translate Text | `Shift+F5`, tray menu → Translate Text…, or the pencil button in the Result Popover | Opens or refocuses the two-pane input editor (`Enter` submits, `Shift+Enter` inserts a newline, `Esc` cancels edit or closes). Short Offline Translation drafts up to 4,096 UTF-8 bytes auto-translate after a 250 ms pause outside IME composition; remote engines wait for explicit submission. |
| Capture Text | `Shift+F6`, tray menu → Capture Text…, or Select Text in Clipboard Image | Freezes all monitors, recognizes text locally, and opens the image workspace in `Capture Text` mode (`Ctrl+1` Image, `Ctrl+2` Text). Sends zero network requests unless the user clicks `Translate Selection` or `Translate Image`. |
| Image Translate | `F6`, tray menu → Capture and Translate…, or Translate Clipboard Image | Freezes all monitors, lets the user drag a crop (`Tab` toggles `Image Translate` ↔ `Capture Text` live), translates recognized paragraphs, and paints translated text onto a copy of the immutable original bitmap. `Ctrl+V` in the workspace loads a clipboard image in the active mode. |
| Reopen Last Screenshot | `F7` or tray menu → Reopen Last Screenshot | Reopens the in-memory `Last Screenshot` with its recognized boxes, translations, and edits without touching the clipboard or rerunning OCR. Passes `F7` straight through to the foreground app when no screenshot is retained. |

### System tray

- Keep the icon, command and optional shortcut in separate columns. Align labels to the left and shortcuts to the right. An update dot occupies its own space. Keep unavailable clipboard and screenshot commands in place with a tooltip and an accessible description explaining what is missing.
- Use the active monitor's work area. On short displays the menu scrolls. Up and Down wrap and skip disabled commands. Home and End jump to the first and last available command. Enter invokes it. Escape dismisses the menu and returns focus to the notification area.
- The guide, Settings and image workspace limit their initial size to the available work area, subject to minimum sizes. The result popover uses its measured size to stay on the lookup monitor as translations stream in. Dragging or resizing it manually releases that positioning.

### Low-level keyboard hook and focus safety

- `KeyboardHookMonitor` runs a dedicated background STA message-pump thread that installs `SetWindowsHookEx(WH_KEYBOARD_LL)` **only** while at least one shortcut in `TriggerKeys` is assigned. Clicking `Clear All` calls `UnhookWindowsHookEx` immediately so Glossa incurs zero global hook overhead when unbound.
- To guarantee Windows never silently drops the hook under `LowLevelHooksTimeout`, `LowLevelKeyboardProc` completes in under 1 ms and never makes cross-process COM/UIA calls synchronously on the hook thread.
- Instead, `FocusStateTracker` listens to `SetWinEventHook(EVENT_OBJECT_FOCUS / EVENT_SYSTEM_FOREGROUND)` and `GetGUIThreadInfo` (caret + active IME composition check), updating an atomic `FocusSnapshot(IsEditableInput, IsImeComposing, IsElevatedTarget, ForegroundHwnd)` asynchronously via background UIA (`ControlType.Edit` / `ControlType.Document`, `ValuePattern.IsReadOnly`).
- Plain character keys (such as single-key `T`) fire **only** when `!IsEditableInput && !IsImeComposing`. Function keys and modifier chords (`F5`, `Shift+F5`, `F6`, `Shift+F6`, `F7`) fire anywhere except when `F7` has no retained screenshot.
- Shortcut JSON upgrades follow `shared/conformance/trigger-migration.json`: explicit `null` bindings remain disabled across upgrades, while missing `reopen`, `selectText`, or `input` fields auto-populate (`F7`, `Shift+F6`, `Shift+F5`) only when their prerequisite default is intact and no existing binding conflicts.

### UIPI (User Interface Privilege Isolation) boundaries

- Glossa runs as a standard `asInvoker` (Medium Integrity Level) desktop process without requiring Administrator UAC prompts.
- Under Windows UIPI, a Medium IL process cannot inject `SendInput` (`Ctrl+C`) into or intercept keys inside an elevated High IL / Administrator window (such as Task Manager or an elevated terminal).
- `UipiInspector` inspects the foreground process token (`TokenIntegrityLevel >= SECURITY_MANDATORY_HIGH_RID`). When a lookup targets an elevated window and UIA cannot read the text directly, Glossa displays an explicit actionable notice recommending `Capture and Translate` (`F6`) rather than failing silently.

### Lossless clipboard selection fallback and `Win+V` privacy

- When UIA `TextPattern.GetSelection()` yields no selection, `SelectionTextReader` snapshots current clipboard formats and records `seq0 = GetClipboardSequenceNumber()`.
- Held modifier keys (`Shift`, `Alt`, `Win`) are cleanly released before synthesizing `Ctrl+C` via `SendInput` and cleaned up in a `try/finally` block so modifiers never stick.
- During temporary clipboard probing and restoration, Glossa writes `DWORD(0)` exclusion markers for the registered Win32 clipboard formats `"ExcludeClipboardContentFromMonitorProcessing"`, `"CanIncludeInClipboardHistory"`, and `"CanUploadToCloudClipboard"` so temporary probes never pollute Windows 11 `Win+V` Clipboard History or Cloud Clipboard sync.
- Glossa waits up to 180 ms for the sequence number to advance to `seq1`. Before restoring the prior snapshot, Glossa re-reads `GetClipboardSequenceNumber()` (plus a brief late-write guard): if any newer external clipboard write occurred after `seq1`, Glossa preserves the user's newer copy untouched (ADR 0004).

## Screen capture, multi-monitor DPI, and local OCR

- **Multi-monitor `PerMonitorV2` virtual desktop**: `ScreenCaptureService` enumerates every active display via `EnumDisplayMonitors` and `GetDpiForMonitor` across the full virtual screen (`SM_XVIRTUALSCREEN`, `SM_YVIRTUALSCREEN`, `SM_CXVIRTUALSCREEN`, `SM_CYVIRTUALSCREEN`), accurately mapping negative monitor coordinates and mixed scaling factors (e.g., `100%` primary + `150%` external monitor).
- **Borderless screen freeze**: On Windows 11 builds supporting `Windows.Graphics.Capture` with `GraphicsCaptureSession.IsBorderRequired = false`, Glossa captures crisp frozen monitor bitmaps without yellow capture borders, falling back cleanly to GDI `BitBlt` / `CopyFromScreen` when WGC is unavailable (e.g., headless CI or older builds).
- **Overlay interaction**: Displays a `W × H px` badge, supports `Space` to pan the selection box, `Alt` to show an edge magnifier loupe, `Arrow` / `Shift+Arrow` for `1 px` / `10 px` corner nudging, `Tab` to switch between `Image Translate` and `Capture Text`, and `Esc` or right-click to cancel without side effects.
- **Clipboard image safety**: Automatic original-image PNG copy on `Image Translate` runs off the UI thread and checks `GetClipboardSequenceNumber()` so any newer user copy wins. `Capture Text` leaves the clipboard untouched by default unless `Automatically copy selected text` is enabled.
- **Local OCR**: `LocalOcrReader` runs official **`PaddlePaddle` PP-OCRv5 Mobile ONNX models** via `Microsoft.ML.OnnxRuntime` (`PaddlePaddle/PP-OCRv5_mobile_det_onnx` → `ch_PP-OCRv5_mobile_det.onnx`, `PaddlePaddle/PP-OCRv5_mobile_rec_onnx` → `ch_PP-OCRv5_rec_mobile_infer.onnx`, and `ppocrv5_dict.txt`, Apache-2.0, ~21.4 MB under `%LOCALAPPDATA%\Glossa\models\ocr\`, downloaded with 5-hop HTTPS-only redirect validation, size checks and SHA-256 verification) with BGR bilinear preprocessing, DBNet box unclipping, and CTC spatial word-box alignment, falling back to local WinRT `Windows.Media.Ocr` when ONNX models are not yet downloaded and `StubImageTextReader` under `--stubs` / `GLOSSA_STUBS=1`.
- **Hover region cache**: When both translation reuse and screenshot retention are enabled, pointer-crop OCR caches at most one region up to `4 MiB` for `2 seconds`, requiring exact rectangle and pixel-byte equality and invalidating in-flight writes when cleared.
- **Image workspace**
  - `Capture Text` has an Image view (`Ctrl+1`) and an editable Text view (`Ctrl+2`). Select individual words or grouped tokens (`9:30`, `16:9`, emails, `AX-941`). Outside text fields, `Ctrl+C` copies the selection or the transcript. `Enter` closes only after a successful copy. Report clipboard errors in the workspace.
  - `Image Translate` has Side-by-Side (`Ctrl+1`), Translated Image (`Ctrl+2`) and Text Comparison (`Ctrl+3`) views. The toolbar selects the view. The footer controls zoom (`Ctrl++`, `Ctrl+-`, `Ctrl+0`). Panning the enlarged image in Side-by-Side scrolls both panes together.
  - The original bitmap stays immutable. Edit a source and choose Retranslate Paragraph to submit just that paragraph. Edits to a translation repaint the copy locally. Reopening a screenshot keeps failed and interrupted paragraphs available for explicit retry with the current engine without resending completed translations. Save PNG with `Ctrl+S` or copy the translated image with `Ctrl+Shift+C`.

## Result Popover and Design System

- **Non-activating floating window**: `PopoverWindow` applies `WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW` and returns `MA_NOACTIVATE` on `WM_MOUSEACTIVATE` during lookup mode. Clicking the Pencil (`Edit Original`) or opening `Translate Text` (`Shift+F5`) switches the window into focusable input mode.
- **Window borders**. The popover and tray menu fill their window bounds up to the rounded corners, with no transparent gutter or shadow. Only framed windows receive DWM chrome, including after a theme change. Check the composed windows against a solid background. A content-only snapshot cannot show a second system border.
- **Reading area**. Automatic lookups open at 432 device-independent pixels wide, or 760 for text longer than 200 characters, within the work area. Each pane scrolls independently. Both use the full available height side by side. In a stack, a short pane gives the longer one the remaining space. Manual resizing can use the work area beyond the automatic height limit of 680.
- **Layout and states**. Both lookup and editing use one column below 640 device-independent pixels and two panes at or above that width. Keep the drag handle, Pin, Close (`Esc` / `Ctrl+W`) and resize grip clear of text and actions. Show input hints, loading and streaming progress, results, fallback notices and recovery actions in place. An unsuccessful F5 lookup must leave an open draft and its result intact.
- **Themes & accessibility**: Uses generated `Glossa.Core.Generated.ThemeTokens` (**Mist Indigo** default, **Teal**, **Sky Blue**) across Light, Dark, and Windows High Contrast (`SystemParameters.HighContrast`), updating live `SolidColorBrush` resources without closing windows or interrupting streams. Success feedback (`Copied`, `Saved`) always uses the dedicated green status tokens (`Success`, `SuccessText`, `SuccessSoft`).
- **Read Aloud**. Settings → Read Aloud lists the local voices selectable through `System.Speech.Synthesis` for each language. It keeps the saved voice ID across UI language changes, offers Automatic and a local sample, and distinguishes loading, unavailable voices and enumeration failure. Only one utterance can play at a time.

## Translation Engines, Cache, and Updates

1. **Offline Translation (`OnDevice`)** — default engine on Windows, powered by **quantized MarianMT / Opus-MT encoder-decoder ONNX models** (`Xenova/opus-mt-en-zh` with `>>cmn_Hans<<` / `>>cmn_Hant<<` script routing and `Xenova/opus-mt-zh-en`) stored under `%LOCALAPPDATA%\Glossa\models\bergamot\` (verified by SHA-256 over HTTPS-only redirects), using pure-C# SentencePiece Unigram (`source.spm` Viterbi subword tokenization) + `Microsoft.ML.OnnxRuntime` Beam-2 CPU inference. Runs offline with no account or API key. See the original Helsinki-NLP model cards for [English to Chinese](https://huggingface.co/Helsinki-NLP/opus-mt-en-zh) and [Chinese to English](https://huggingface.co/Helsinki-NLP/opus-mt-zh-en) for provenance and licensing.
2. **ChatGPT** — official OAuth 2.0 + PKCE localhost callback (`127.0.0.1`) and Responses SSE API ([ADR 0002](../adr/0002-engines-use-only-the-users-own-officially-permitted-access.md)).
3. **API Key** — any OpenAI-compatible `HTTPS` endpoint (or `http://localhost`, `127.0.0.1`, `::1` without forwarding cloud keys), `AllowAutoRedirect = false`.
4. **Claude Code** — invokes the user's unmodified `claude.exe` (`CreateNoWindow = true`, `UseShellExecute = false`, UTF-8 without BOM stdin/stdout, `--input-format stream-json`, `--tools ""`, `--strict-mcp-config`, `--no-session-persistence`, `/clear` between turns).
5. **Google Cloud Translation** — official v2 REST endpoint using `X-Goog-Api-Key` header and HTML entity decoding.
6. **Gemini** — `gemini-3.5-flash-lite:streamGenerateContent?alt=sse` with dedicated `x-goog-api-key` header (never in URL), `thinkingLevel: MINIMAL`, skipping `thought: true` parts, and surfacing free-tier data-use disclosure in Settings.

- **Fallback & preview rules**: For short English ↔ Simplified Chinese requests (`<= 256` UTF-8 bytes), **only** `Google Cloud` may show a labeled `Offline Preview` (`Local Preview`) after 80 ms when Offline Translation is installed and automatically fall back after 5 s without first text or on error. All four AI engines (`ChatGPT`, `API Key`, `Claude Code`, `Gemini`) wait up to 30 s with **no** automatic fallback; after 1.5 s or on error, the popover offers an explicit manual switch button when Offline Translation is ready.
- **Test Translation**: Settings → Engines sends `"The meeting starts at 9:30."` (English → Simplified Chinese), bypasses cache, disables fallback, enforces a 15 s first-text timeout, and displays time-to-first-text and total completion in milliseconds.
- **Cache**: Holds up to `128` completed entries for `120 seconds` in memory (`<= 2,048` UTF-8 input bytes, `<= 4,096` UTF-8 output bytes), keyed by exact UTF-8 byte sequence (NFC ≠ NFD), explicit vs. auto source, target, engine, and `isTermLookup`. Changing engine settings/accounts or disabling reuse calls `Retire()` so in-flight requests cannot refill the old cache.
- **Updates**: Velopack lifecycle hooks run before WPF startup. Automatic application of pending packages is disabled. An explicitly configured update check requires a valid detached Ed25519 feed signature. Unsigned builds link to GitHub Releases for manual installation. A checksum file alone cannot establish publisher identity.

## Preview and automated visual verification

- Use `Glossa.exe --stubs --preview <scene>` with `--light` / `--dark`, `--theme indigo|teal|sky`, `--lang en|zh-Hans` and optionally `--snapshot <output.png>`. The [scene list](../../windows/scripts/screenshots.ps1) includes `tray-menu`, `tray-menu-ready`, `region-picker`, the popover and image workspaces, every Settings section and the Setup Guide states.
- Other launch options include `GLOSSA_STUBS=1`, `--software-render` (`GLOSSA_SOFTWARE_RENDER=1`), `--open-settings` and `--open-composer`.
- Preview mode uses an isolated single-instance preview mutex, in-memory settings/secrets/clipboard, and deterministic bilingual stub data without creating persistent tray state or modifying `%LOCALAPPDATA%\Glossa`.
- `windows/scripts/preview.ps1` launches an interactive preview window for live inspection, and `windows/scripts/screenshots.ps1` batch-renders all scenes across Light/Dark and all three Accent Themes, with additional Chinese and high-contrast snapshots, into `windows/build/screenshots/`.
