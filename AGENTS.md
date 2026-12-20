# AGENTS.md

Glossa is a native desktop translator for macOS (Swift 6 menu-bar app at the repository root) and Windows (C# / .NET 10 + WPF system-tray app under `windows/`). Read `GLOSSARY.md` for terms, `docs/spec.md` (macOS) and `docs/windows/spec.md` (Windows) for what v1 does, and `docs/adr/` for decisions you must not undo.

- **Windows client**: see `windows/AGENTS.md` for .NET 10 build, test, preview, screenshot, and DPAPI rules.
- **Shared contracts & conformance**: `shared/` holds declarative L1 tokens, bilingual strings, and engine prompts (`python3 shared/scripts/generate.py`, verified by `python3 shared/scripts/check_macos_parity.py`) plus L2 JSON conformance vectors (`shared/conformance/*.json`, tracked by `windows/conformance-pending.json`; see ADR 0006).

## Build and test

- Xcode is not installed and not required. Build with SwiftPM and the Command Line Tools: `swift build`, `swift test`.
- Tests use swift-testing from source (`import Testing`), never XCTest: the Command Line Tools have no XCTest and no Testing macro plugin.
- Run only the affected test target while working: `swift test --filter GlossaEnginesTests`.
- If two agents build at once, pass a separate `--scratch-path .build-<name>` so `.build` does not collide.
- SwiftUI `@State` needs a macro plugin the Command Line Tools lack; use `ViewState` (`SwiftUICore.State`) instead.
- Start the UI only as an independent application bundle through Launch Services. Never execute the SwiftPM GUI binary, including via `swift run`. `scripts/preview.sh` sets `GLOSSA_STUBS=1` and isolates the fixture app’s preferences and clipboard.
- After any user-visible UI change, run `scripts/screenshots.sh --before HEAD` for all debug scenes in both appearances and inspect `build/screenshots/`. When interactive owner review is needed, start `scripts/preview.sh <scene> [--dark]` in the background. Live preview stays single-instance across worktrees for the same preview bundle ID (new runs replace any earlier preview), creates no menu-bar icon so only the installed app owns the menu bar, refreshes on source changes while open, and exits both the preview app and watcher automatically once the owner closes the preview window. Production Glossa also refuses duplicate instances and activates the running copy instead. Use `--snapshot <absolute-prefix>` for a single background render without taking keyboard focus. The owner does not run these steps.
- `scripts/bundle.sh` builds `build/app.noindex/Glossa.app`; see `docs/release.md` for releases.
- For a local update use `scripts/install-dev.sh`. It verifies the staged signature, preserves installed Sparkle update keys (`SUPublicEDKey`/`SUFeedURL`) unless `--allow-disable-updates` is passed, stops only the independently launched app at the installation path by pid and opens its replacement. It refuses other running copies. It keeps the previous bundle in `build/rollback.noindex` and only reads permission grants. Keep the stable signing certificate. Only the owner decides on `--new-cert`. Exit status 2 with an `ACTION NEEDED:` line means a permission needs granting. Pass the line to the owner and report the remaining step. Never give the owner an ad-hoc build.

## Module boundaries

| Target | Owns | May import |
|---|---|---|
| `GlossaCore` | Domain types, protocols, pure logic | Foundation, NaturalLanguage, CoreGraphics |
| `GlossaEngines` | One file per Translation Engine, secret storage | GlossaCore, Foundation, Translation, Security |
| `GlossaCapture` | Text under the pointer, selection, OCR, Trigger Key | GlossaCore, AppKit, ApplicationServices, Vision, ScreenCaptureKit |
| `Glossa` | Composition root and all UI | everything above, AppKit, SwiftUI, VisionKit, AVFAudio (on-device Read Aloud), Translation (language-pack download prompt), Sparkle |

Engines and Capture never import each other; the app wires them together.

## Rules

- Engines use only access the provider officially permits (ADR 0002). Never read, copy or store another app's credentials or session tokens.
- Nothing leaves the Mac except requests to the engine the user picked and the update feed. No telemetry, no history on disk.
- Secrets go through `FileSecretStore` (`~/Library/Application Support/Glossa/secrets.json`, folder 0700, file 0600); `Settings` holds only non-secret values. Not the Keychain: without a Team ID it trusts one build's code hash and asks for the login password after every update. `KeychainStore` stays only to migrate older builds' secrets.
- Use `Sources/Glossa/Theme.swift` for colours, radii and type sizes. Mist Indigo is the default. Verify Teal and Sky Blue too. Keep success feedback distinct from primary actions, selection and focus.
- Cover behaviour changes with swift-testing. Skip tests for styling alone. Before adding a case, identify the failure existing tests miss. Replace redundant examples and preserve distinct regressions.
- After changing `Tests/`, run `python3 scripts/check-test-budget.py --tighten` and include any decrease in `.test-budget.json`. Never raise limits just to pass CI. See `CONTRIBUTING.md` for exceptions.
- Comment baseline (`CI Comments`): do not add code-restating or history comments (or Python docstrings in scripts); any needed full-line comment block must carry `WHY:`, `HACK(<issue>)`, or `ADR-<n>`. Before pushing, run `python3 scripts/check-prepush.py` (runs shared-contract parity, Swift test line-budget check, and `scripts/comment-ratchet.py check` with a diff fallback when `cloc` is absent).
- Keep local absolute paths, private directories and personal tool configuration out of the public repository.
