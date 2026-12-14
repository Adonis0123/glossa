# Contributing to Glossa

Begin by reading the [user guide](README.md), [glossary](GLOSSARY.md), [behaviour](docs/spec.md) and [native app boundaries](AGENTS.md).

## First build

Install Swift 6.2+ and the Command Line Tools for macOS 26. Run `swift build` from the project root to build the package and `swift test` to run the swift-testing suites. Filter tests during development with commands such as `swift test --filter GlossaCaptureTests`. Separate builds can use separate SwiftPM scratch directories.

To launch a native preview, [set up a signing identity](docs/release.md#local-development) and run `scripts/preview.sh pickSelected`. Press Control-C to stop the watcher. Run `scripts/preview.sh onboarding --dark` to check a second appearance. The preview uses its own application identifier, preferences and clipboard. Start the application through these scripts so it runs independently of the terminal.

## Good changes to send

- When reporting recognition errors, provide a **synthetic** image with the same typography and words, along with your macOS version, the selected language pair, the expected text and the actual selection. Add the display scale if the first or last character was difficult to select.
- Never include raw screenshots, recognized text, personal paths, keys or provider responses in logs, test fixtures or issues. Check commit metadata before sharing a branch.
- Verify changed behaviour with swift-testing. Test both copy and paste. Cover cancellation, slow or failed requests and missing permissions. Cancelling a capture must leave the previous document and clipboard unchanged.
- For interface changes, compare both appearances with `scripts/screenshots.sh --before HEAD` inside a Git checkout. Inspect the windows in `build/screenshots`. Capture intermediate frames for motion changes. Verify Reduce Motion separately.
- Update both language editions of the README at the same time. `scripts/readme-images.sh` regenerates all 14 images (7 per language) covering the built-in ticket, typed translation, point-to-translate, onboarding, and settings using Vision and installed Apple English and Simplified Chinese packs. It captures only the preview's own windows. Inspect every generated image before including it.
- When integrating an engine, document its [official access method](docs/adr/0002-engines-use-only-the-users-own-officially-permitted-access.md), the data sent, cancellation behaviour and costs. Do not trigger automatic network work during a text-only capture.

## Where to look

| Area | Source |
|---|---|
| Shortcuts, languages and request cache | [GlossaCore](Sources/GlossaCore) |
| Pointer, selected text and text recognition | [GlossaCapture](Sources/GlossaCapture) |
| Translation providers and credentials | [GlossaEngines](Sources/GlossaEngines) |
| Menu, image workspace, settings and updates | [Glossa](Sources/Glossa) |

Read [capture and updates](docs/architecture/2026-12-14-text-capture-and-updates.md), [pointer lookup](docs/architecture/2026-12-13-hover.md), [translation](docs/architecture/2026-12-13-translation.md) and [release instructions](docs/release.md) for further detail.
