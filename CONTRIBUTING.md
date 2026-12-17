# Contributing to Glossa

Start with the [user guide](README.md), [glossary](GLOSSARY.md), [Windows behavior](docs/windows/spec.md), [macOS behavior](docs/spec.md) and [native app boundaries](AGENTS.md).

## First build

### Windows

On Windows 10 22H2 or Windows 11 x64, install the .NET 10 SDK. In PowerShell at the repository root, run `dotnet build windows/Glossa.sln` and `dotnet test windows/Glossa.sln`. Use `./windows/scripts/preview.ps1 -Scene popover-hover` for a lookup with sample data. See the [Windows development guide](windows/AGENTS.md) for isolated build directories and the shared test vectors.

For UI changes, compare the output of `./windows/scripts/screenshots.ps1` before and after editing. Inspect the running window too. Snapshots cannot verify focus or click handling. To refresh the Windows README images, use the light `capture-text` and `popover-hover` scenes in both languages. Copy them to `docs/images/windows-<scene>-<language>.png` using `en` and `zh-CN`.

### macOS

Install Swift 6.2+ and the Command Line Tools for macOS 26. From the project root, run `swift build` to build the package and `swift test` to run the swift-testing suites. To run a subset while working, filter with a command like `swift test --filter GlossaCaptureTests`. You can also point separate builds at separate SwiftPM scratch directories.

To launch a native preview, [set up a signing identity](docs/release.md#local-development) and run `scripts/preview.sh pickSelected`. Close the preview window or press Control-C to stop both the preview and its watcher, or run `scripts/preview.sh onboarding --dark` to check dark appearance. Live preview stays single-instance per repository, creates no menu-bar icon, and uses its own application identifier, preferences, and clipboard. Always launch it through these scripts so it runs independently of your terminal.

## Keep tests focused

After changing `Tests/`, run `python3 scripts/check-test-budget.py --tighten`. It runs the full suite once and lowers the limits in `.test-budget.json` for test functions, executed cases (including parameter combinations), and nonblank Swift lines. Include the updated file with your change. A failed run or an increase in any metric leaves the file untouched. CI runs the same command without `--tighten` and rejects both increases and unrecorded reductions.

Keep one representative input for each distinct failure. Preserve boundaries such as cancellation, permission denial, credential handling and late clipboard writes. Prefer replacing a redundant example with a regression case that fails before the fix. Do not hide cases in loops or compress code to fit. If a new failure cannot be covered within the budget, explain the failure and the smallest necessary increase in the pull request. Never drop a distinct regression to make room.

## Good changes to send

- When reporting recognition errors, share a **synthetic** image with the same typography and words, plus your operating system and version, Glossa version, language pair, expected text, and actual selection. Include your display scale if the first or last character was hard to select.
- Keep raw screenshots, recognized text, personal paths, keys, and provider responses out of logs, test fixtures, and issues. Check your commit metadata before sharing a branch.
- Verify behavior changes with xUnit on Windows or swift-testing on macOS. Test both copy and paste, and cover cancellation, slow or failed requests, and missing permissions. Canceling a capture must leave the previous document and clipboard untouched.
- For macOS UI changes, compare Light and Dark appearances with `scripts/screenshots.sh --before HEAD` inside a Git checkout, then inspect the windows in `build/screenshots`. For motion changes, capture intermediate frames and verify Reduce Motion separately.
- Update both language editions of the README together. Run `scripts/readme-images.sh` to regenerate the macOS app views per language. The script uses Vision and the installed Apple English and Simplified Chinese packs. It captures only the preview’s own windows. Inspect every image before including it. The installer screenshot comes from the mounted DMG.
- When adding an engine, document its [official access method](docs/adr/0002-engines-use-only-the-users-own-officially-permitted-access.md), what data it sends, how cancellation works, and any costs. Never trigger automatic network requests during a text-only capture.

## Where to look

| Area | Windows | macOS |
|---|---|---|
| Languages and request cache | [Glossa.Core](windows/src/Glossa.Core) | [GlossaCore](Sources/GlossaCore) |
| Shortcuts, selection and text recognition | [Glossa.Capture](windows/src/Glossa.Capture) | [GlossaCapture](Sources/GlossaCapture) |
| Translation providers and credentials | [Glossa.Engines](windows/src/Glossa.Engines) | [GlossaEngines](Sources/GlossaEngines) |
| Menu, image workspace, settings and updates | [Glossa.App](windows/src/Glossa.App) | [Glossa](Sources/Glossa) |

For deeper context, see [capture and updates](docs/architecture/2026-12-14-text-capture-and-updates.md), [pointer lookup](docs/architecture/2026-12-13-hover.md), [translation](docs/architecture/2026-12-13-translation.md), [engine trials](docs/architecture/2026-12-14-engine-trials.md), and [release instructions](docs/release.md).
