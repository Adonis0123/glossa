# Native app per platform: Swift on macOS, Windows later as a separate native app

Glossa ships macOS first and Windows later. We write the macOS app in Swift (SwiftUI for settings, AppKit for the Result Popover and image window, menu-bar only) and will write the Windows app separately in C#/WinUI 3, sharing only the glossary and design docs. The hard parts — reading text under the pointer (Accessibility API), intercepting the Trigger Key only outside text inputs (CGEventTap), a non-activating floating panel, Live Text for Image Text Copy (VisionKit), and on-device translation (Apple Translation) — are first-class Swift APIs, and Apple Translation and VisionKit have no non-Swift API at all.

## Considered Options

- **Tauri 2 with native modules per platform.** Rejected: the macOS core would still be Swift behind a swift-rs bridge, adding an FFI layer and a second build chain while saving only on a UI that is deliberately tiny. The Rust building blocks it would lean on (pot-desktop, pot-app/Selection) were archived in September 2026, and no crate does conditional single-key interception.
- **Electron.** Rejected for startup time, memory, and the same need for native addons.

## Consequences

- Translation and settings logic is written twice. If that becomes painful, extract a small shared core then, not now.
- Minimum macOS is 26, the first version where `TranslationSession(installedSource:target:)` works without SwiftUI's `.translationTask`.
- Distribution is open source (GPL-3.0) outside the Mac App Store, because the App Store sandbox conflicts with global key interception and reading other apps' text. Until there is a paid Apple Developer account, releases are signed with one long-lived self-signed certificate so macOS keeps the user's Accessibility and Screen Recording grants across updates, shipped via GitHub Releases, Sparkle 2 (EdDSA) and a self-hosted Homebrew tap; official homebrew-cask disables casks that fail Gatekeeper since September 2026.

## Implementation snapshot

The [capture and update design](../architecture/2026-12-14-text-capture-and-updates.md) maps native text selection and release verification to their current modules. The image window uses Vision word geometry and AppKit text views to share selections across the canvas and transcript.
