# Native app per platform: Swift on macOS, Windows later as a separate native app

Glossa ships on macOS first, with Windows planned for later. The macOS app is built in Swift as a menu-bar-only app using SwiftUI for settings and AppKit for the Result Popover and image window, while the future Windows app will be written separately in C#/WinUI 3, sharing only the glossary and design docs. Core capabilities — reading text under the pointer via the Accessibility API, intercepting the Trigger Key only outside text inputs via CGEventTap, rendering a non-activating floating panel, Live Text for Image Text Copy via VisionKit, and on-device translation via Apple Translation — rely on first-class Swift APIs, and Apple Translation and VisionKit offer no non-Swift APIs.

## Considered Options

- **Tauri 2 with native modules per platform.** Rejected because the macOS core would still require Swift behind a swift-rs bridge, introducing an FFI layer and a second build chain only to share a deliberately minimal UI. The Rust dependencies it would rely on (pot-desktop, pot-app/Selection) were archived in September 2026, and no existing crate supports conditional single-key interception.
- **Electron.** Rejected due to startup latency, memory overhead, and the same requirement for native addons.

## Consequences

- Translation and settings logic will be implemented separately per platform. If maintaining both becomes painful, we can extract a small shared core later rather than now.
- The minimum supported version is macOS 26, the first release where `TranslationSession(installedSource:target:)` works without SwiftUI's `.translationTask`.
- Glossa is distributed as open-source software (GPL-3.0) outside the Mac App Store, since the App Store sandbox conflicts with global key interception and reading text from other apps. Until a paid Apple Developer account is in place, releases are signed with a single long-lived self-signed certificate so macOS preserves Accessibility and Screen Recording grants across updates, and are distributed through GitHub Releases, Sparkle 2 (EdDSA), and a self-hosted Homebrew tap. Official homebrew-cask has disabled casks that fail Gatekeeper since September 2026.

## Implementation snapshot

The [capture and update design](../architecture/2026-12-14-text-capture-and-updates.md) maps native text selection and release verification to their current modules. In the image window, Vision word geometry and AppKit text views work together to synchronize selections between the canvas and the transcript.
