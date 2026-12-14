# Contributing to Glossa

Start with the [user guide](README.md), [glossary](GLOSSARY.md), [behaviour](docs/spec.md) and [native app boundaries](AGENTS.md).

## First build

Use Swift 6.2+ and the Command Line Tools for macOS 26. From the project root, `swift build` builds the package and `swift test` runs the swift-testing suites. Use a filter such as `swift test --filter GlossaCaptureTests` during development. Different builds can use separate SwiftPM scratch directories.

For a native preview, [set up a signing identity](docs/release.md#local-development) and run `scripts/preview.sh pickSelected`. Close the watcher with Control-C. Use `scripts/preview.sh onboarding --dark` for a second appearance. The preview has an independent application identifier, preferences and clipboard. Launch the application through the scripts so it runs independently of the terminal.

## Good changes to send

- When reporting recognition errors, share a **synthetic** image containing the same typography and words, your macOS version, the selected language pair, expected text and actual selection. Include the display scale if the first or last character was hard to select.
- Keep raw screenshots, recognized text, personal paths, keys and provider responses out of logs, test fixtures and issues. Inspect commit metadata before sharing a branch.
- Test the changed behaviour with swift-testing. Check both copy and paste. Cover cancellation, a slow or failed request and missing permissions. A capture that is cancelled must keep the previous document and clipboard intact.
- For interface changes, compare both appearances using `scripts/screenshots.sh --before HEAD` in a Git checkout. Review the windows in `build/screenshots`. Motion needs intermediate frames. Check Reduce Motion separately.
- Change both language editions of the README together. `scripts/readme-images.sh` refreshes the twelve images using the built-in ticket, a sample sentence, two settings panels, Vision and installed Apple English and Simplified Chinese packs. It captures only the preview’s own windows. Review all eight before including them.
- For an engine integration, document its [official access method](docs/adr/0002-engines-use-only-the-users-own-officially-permitted-access.md), the data sent, cancellation and costs. Avoid automatic network work on a text-only capture.

## Where to look

| Area | Source |
|---|---|
| Shortcuts, languages, request cache | [GlossaCore](Sources/GlossaCore) |
| Pointer, selected text and recognition | [GlossaCapture](Sources/GlossaCapture) |
| Translation providers and credentials | [GlossaEngines](Sources/GlossaEngines) |
| Menu, image workspace, settings and updates | [Glossa](Sources/Glossa) |

See [capture and updates](docs/architecture/2026-12-14-text-capture-and-updates.md), [pointer lookup](docs/architecture/2026-12-13-hover.md), [translation](docs/architecture/2026-12-13-translation.md) and [release instructions](docs/release.md).
