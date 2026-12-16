# Native app per platform: Swift on macOS, Windows later as a separate native app

Glossa ships on macOS first, with Windows planned for later. The macOS app runs in Swift as a menu-bar-only app, using SwiftUI for settings and AppKit for the Result Popover and image window. When we build the Windows app, we will write it separately in C#/WinUI 3 and share only the glossary and design docs. Glossa's core features rely on first-class Swift APIs — reading text under the pointer via the Accessibility API, intercepting the Trigger Key only outside text inputs via CGEventTap, rendering a non-activating floating panel, Live Text for Image Text Copy via VisionKit, and on-device translation via Apple Translation. Apple Translation and VisionKit have no non-Swift APIs.

## Considered Options

- **Tauri 2 with native modules per platform.** Rejected because the macOS core would still require Swift behind a swift-rs bridge, introducing an FFI layer and a second build chain only to share a deliberately minimal UI. The Rust dependencies it would rely on (pot-desktop, pot-app/Selection) were archived in September 2026, and no existing crate supports conditional single-key interception.
- **Electron.** Rejected due to startup latency, memory overhead, and the same requirement for native addons.

## Consequences

- Each platform implements its own translation and settings logic. If maintaining both gets painful later, we can extract a small shared core then.
- The minimum supported version is macOS 26, the first release where `TranslationSession(installedSource:target:)` works without SwiftUI's `.translationTask`.
- We distribute Glossa as open-source software (GPL-3.0) outside the Mac App Store because the App Store sandbox conflicts with global key interception and reading text from other apps. Until we have a paid Apple Developer account, we sign releases with a single long-lived self-signed certificate so macOS keeps Accessibility and Screen Recording permissions across updates. Releases go out through GitHub Releases, Sparkle 2 (EdDSA), and a self-hosted Homebrew tap, since official homebrew-cask has disabled casks that fail Gatekeeper since September 2026.

## Implementation snapshot

The [capture and update design](../architecture/2026-12-14-text-capture-and-updates.md) maps native text selection and release verification to their current modules. In the image window, Vision word geometry and AppKit text views work together to synchronize selections between the canvas and the transcript.

The [community update design](../architecture/2026-12-16-incremental-updates.md) describes the optional signed patch, full archive recovery and installation choices.

The [Read Aloud design](../architecture/2026-12-16-read-aloud.md) shows how lookups, drafts and Image Translate share the native macOS speech synthesizer.
