# Native app per platform: Swift on macOS, C# / .NET 10 + WPF on Windows

Glossa ships as a native desktop utility on each operating system rather than a single cross-platform GUI runtime.

- **macOS** runs in Swift 6 as a menu-bar-only app (`LSUIElement`), using SwiftUI for settings and AppKit for the non-activating Result Popover and image workspace. Its core workflows rely on first-class Apple frameworks — Accessibility (`AXUIElement`), `CGEventTap` conditional single-key interception, non-activating `NSPanel`, Vision / VisionKit OCR, `AVSpeechSynthesizer` Read Aloud, and on-device `TranslationSession`.
- **Windows** runs in **C# / .NET 10 + WPF** as a system-tray utility (`Glossa.sln` under `windows/`). Both apps live in the same monorepo and share declarative L1 tokens/strings/prompts and L2 JSON conformance suites without coupling their build toolchains (see [ADR 0006](0006-shared-contracts-and-independent-platforms.md)).

## Why WPF on .NET 10 Instead of WinUI 3

An earlier draft of this record penciled in C#/WinUI 3 for Windows. Evaluating Glossa's actual desktop windowing and distribution requirements moved the Windows client to **WPF on .NET 10**:

- **True non-activating Result Popover.** Hover Translate and Selection Translate must open beside the cursor and accept clicks (language switch, copy, Read Aloud, engine chips) without stealing keyboard focus from the user's active editor or browser. WPF exposes direct `HwndSource` message hooks (`WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW` plus returning `MA_NOACTIVATE` from `WM_MOUSEACTIVATE`), whereas WinUI 3's `DesktopWindowXamlSource` island model fights focus prevention and lacks a first-class non-activating popup host.
- **Multi-monitor `PerMonitorV2` frozen-screen overlays and low-level hooks.** Region capture spans negative virtual-screen coordinates across mixed-DPI monitors (`100%` + `150%`/`200%`), paired with `WH_KEYBOARD_LL` and `SetWinEventHook` focus tracking. WPF on .NET 10 integrates cleanly with Win32 HWND coordinates, DWM rounded corners (`DWMWA_WINDOW_CORNER_PREFERENCE`), and system High Contrast (`SystemParameters.HighContrast`).
- **Frictionless unpackaged deployment.** Glossa distributes via Velopack installers and a zero-install Portable ZIP without requiring MSIX identity or the Windows App SDK runtime bootstrapper.
- **Deterministic off-screen visual verification.** WPF's `RenderTargetBitmap` renders every `--preview <scene> --snapshot <path>` fixture window cleanly in background CLI and CI runs without taking desktop focus.

## Considered Cross-Platform Options

- **Tauri 2 with native modules per platform.** Rejected because the macOS core would still require Swift behind a `swift-rs` bridge and Windows would still require native Win32/UIA hooks, introducing FFI layers and a WebView2/WebKit build chain only to share a deliberately minimal utility UI.
- **Electron.** Rejected due to startup latency, baseline memory footprint for an always-on tray app, and the same requirement for native per-OS addons.
- **WinUI 3 / Windows App SDK for Windows.** Rejected for the non-activating windowing, unpackaged portable deployment, and headless snapshot constraints noted above.

## Consequences

- Each platform owns native implementations of capture, OCR, local translation, secret storage, UI, and updates (`Sources/` on macOS, `windows/src/` on Windows), while sharing declarative design tokens, bilingual UI copy, prompt templates, and JSON conformance vectors via `shared/` ([ADR 0006](0006-shared-contracts-and-independent-platforms.md)).
- The minimum supported macOS version is macOS 26, the first release where `TranslationSession(installedSource:target:)` works without SwiftUI's `.translationTask`. The minimum supported Windows version is Windows 10 22H2 (64-bit) / Windows 11.
- We distribute Glossa as open-source software (GPL-3.0) outside app store sandboxes because sandboxing conflicts with conditional global key interception and cross-app text reading:
  - **macOS** distributes via GitHub Releases, Sparkle 2 (EdDSA), and a self-hosted Homebrew tap, signed with a stable certificate so macOS preserves Accessibility and Screen Recording grants across updates.
  - **Windows** distributes via GitHub Releases (`win-v*` tags) as a Velopack setup package and a Portable ZIP, supporting SignPath Foundation Authenticode signing and detached Ed25519 update verification.

## Implementation snapshot

The [cross-platform monorepo design](../architecture/2026-12-16-cross-platform-monorepo.md) maps the shared L1/L2 contract layer alongside the macOS Swift targets and Windows .NET 10 assemblies.

The [capture and update design](../architecture/2026-12-14-text-capture-and-updates.md) maps native macOS text selection and release verification to their modules.

The [community update design](../architecture/2026-12-16-incremental-updates.md) describes the optional signed patch, full archive recovery, and installation choices on macOS.

The [Read Aloud design](../architecture/2026-12-16-read-aloud.md) shows how lookups, drafts, and Image Translate share the native speech synthesizer.

See the [Windows offline setup snapshot](../architecture/2026-12-17-windows-offline-setup.md) for installation, shared download ownership, and the first local translation.
