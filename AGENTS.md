# AGENTS.md

Keyling is a native desktop translator: a Swift 6 menu-bar app for macOS at the repository root, and a C# / .NET 10 WPF tray app under `windows/` (see `windows/AGENTS.md`).

People see the name Keyling. Glossa stays in everything existing installs or links depend on: bundle and package ids, data folders, `Glossa.app`, the main executable `Glossa.exe`, release files and module names. Never rename those along with visible text. The launcher at the top of the Windows portable ZIP is the exception: Velopack names it `Keyling.exe`.

## Checks

- Run `scripts/check.sh` before you finish, or `scripts/check.sh --full` to add `swift build` and the full test suite with its size budget. Each failure says how to fix it.
- Xcode is not installed. Use SwiftPM with the Command Line Tools and test one target while working: `swift test -j 2 --filter GlossaEnginesTests`. If another agent may be building, pass `--scratch-path .build-<name>`.
- Always cap SwiftPM parallelism with `-j` (`swift build -j 2`, `swift test -j 2`). Keep total concurrent `swift build` / `swift test` `-j` slots across all active `glossa` worktrees `<= 8` (at most 4 parallel lanes at `-j 2`, or 1 integration lane at `-j 4` plus at most 2 lanes at `-j 2`). Helper scripts share the same budget: `scripts/check.sh --full` and `scripts/check-test-budget.py` default to `-j 2` (`GLOSSA_SWIFT_JOBS` or `-j`/`--jobs` overrides), while packaging and preview scripts (`bundle.sh`, `preview.sh`, `screenshots.sh`, `readme-images.sh`) use `swift build -j 4` (4 slots each). Keep `.sourcekit-lsp/config.json` (`backgroundIndexing: false`) intact so editor LSP sessions do not spawn uncapped background index builds.
- Strings, theme tokens and engine prompts shared with Windows live in `shared/`.

## Rules no check catches

- Engines use only access the provider officially permits. Never read, copy or store another app's credentials or session tokens.
- No telemetry, and no translation or screenshot history on disk. The one exception is what the user copies, once they turn on clipboard history: `GlossaClipboard` alone writes it, encrypted. `Settings` holds only non-secret values.
- Whoever borrows or writes the clipboard goes through `ClipboardLoan` or `ClipPaster`, or the history records Keyling's own work. Items in a private category never reach an engine. Everything else stays on the Mac until the user picks an AI or translate action, or turns on title suggestions, which skip private categories and likely secrets.
- Cover behaviour changes with swift-testing; skip tests for styling alone. Name the failure existing tests miss before adding a case.
- UI uses `Sources/Glossa/Theme.swift` for colours, radii and type sizes. Keep success feedback distinct from primary actions, selection and focus.
- After a user-visible UI change, run `scripts/screenshots.sh --before HEAD` and inspect `build/screenshots/` in both appearances and in Keyling Yellow, Arc Blue, Arc Emerald and Arc Charcoal. Those pictures show inactive windows, so switches, menus and segments come out grey: check those colours against `Theme.swift` first. Open a live `scripts/preview.sh` window only when that cannot settle it: tell the owner how many windows and for how long, take every picture in one pass, then close them. Never relaunch previews in a loop, keep taking focus, or drive the mouse or keyboard on the owner's desktop. For owner review, show the before and after pictures side by side; start `scripts/preview.sh <scene> [--dark]` when the owner asks to try it live. The owner does not run these steps.
- `scripts/install-dev.sh` installs a local build (`docs/release.md` covers releases). If it exits 2 with `ACTION NEEDED:`, pass that line to the owner. Only the owner decides on `--new-cert`.
