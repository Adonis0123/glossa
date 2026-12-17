# Shared declarative contracts and independent platform lifecycles in one monorepo

Glossa ships native macOS (Swift 6 / AppKit + SwiftUI) and native Windows (C# / .NET 10 + WPF) applications from a single repository ([ADR 0001](0001-native-per-platform.md)). Both clients must stay faithful to the same visual language, bilingual copy, engine prompts, security boundaries ([ADR 0002](0002-engines-use-only-the-users-own-officially-permitted-access.md)), clipboard safety ([ADR 0004](0004-protect-newer-clipboard-writes.md)), and edge-case domain rules — without forcing a shared runtime, FFI layer, or lockstep OS releases.

## Decision

1. **Monorepo with zero cross-toolchain build coupling.**
   - macOS remains rooted at `Package.swift`, `Sources/`, `Tests/`, `scripts/`, and `packaging/`, building solely with SwiftPM and the macOS Command Line Tools.
   - Windows lives under `windows/` (`windows/Glossa.sln`, `windows/src/`, `windows/tests/`, `windows/scripts/`, `windows/packaging/`), building solely with the .NET 10 SDK.
   - Neither platform requires the other platform's SDK or OS to build, preview, or test.

2. **L1 Declarative Data Contracts + Deterministic Stdlib Codegen (`shared/`).**
   - `shared/tokens/theme.json` defines Mist Indigo, Teal, and Sky Blue palettes across Light, Dark, High-Contrast Light, and High-Contrast Dark, alongside semantic status tokens (`success`, `warning`, `danger`), corner radii, font sizes, and motion timings.
   - `shared/strings/common.json` plus thin platform overlays `shared/strings/macos.json` (`⌘`, `⌥`, `Apple Translation`, `Apple Preview`) and `shared/strings/windows.json` (`Ctrl+`, `Alt`, `Offline Translation`, `Offline Preview`, DPAPI & UIPI notices) define bilingual English and Simplified Chinese (`zh-Hans`) copy.
   - `shared/engines/prompts.json` and `shared/engines/defaults.json` define system prompts, prompt-injection guards, term-lookup vs. paragraph instructions, test sentence (`"The meeting starts at 9:30."`), cache bounds (`128` entries, `120s` TTL, `2048B` input, `4096B` output), alignment limits (`96` words), and fallback timeouts (`5s` / `30s`).
   - `shared/scripts/generate.py` uses only the Python 3 standard library to emit deterministic `windows/src/Glossa.Core/Generated/{ThemeTokens,UIStrings,EngineDefaults}.g.cs` and `shared/generated/macos/*.generated.swift`, supporting `--check` in CI.
   - `shared/scripts/check_macos_parity.py` parses `Sources/Glossa/Theme.swift`, `Sources/Glossa/Strings.swift`, `Sources/GlossaEngines/HTTP.swift`, `Sources/GlossaCore/TranslationCache.swift`, and `Sources/GlossaCore/Translator.swift` directly on `ubuntu-latest` in under 10 seconds to prove 100% parity without modifying macOS Swift files.

3. **L2 JSON Conformance Fixtures + Async Pending Ledger.**
   - `shared/conformance/` captures real edge-case vectors extracted from Glossa's test suite:
     - `sse-parser.json` (OpenAI completions `[DONE]`/refusal/content_filter/split UTF-8 bytes, Responses API events, Gemini `thought: true` filtering, `usageMetadata` frames, safety blocks, premature EOF)
     - `language-rules.json` (Chinese → `en`, non-Chinese → `zh-Hans`, short Latin UI token heuristics, image literal preservation for numbers/timecodes/codes)
     - `sentence-locator.json` (pointer index → trimmed sentence + focused word UTF-16 range, hyphenated `e-mail`, apostrophe `don't`, repeated words, CJK+Latin mix, whitespace/punctuation null handling)
     - `cache-rules.json` (exact UTF-8 byte keys keeping NFC and NFD distinct, `isTermLookup` separation, `2048B`/`4096B` limits, FIFO eviction, `Retire()` invalidation)
     - `trigger-migration.json` (legacy shortcut JSON upgrades where explicit `null` stays disabled and new defaults populate only when non-conflicting)
     - `http-errors.json` (status + body → `EngineErrorKind` without echoing secrets or source text, plus HTTPS / loopback HTTP endpoint validation)
   - `windows/conformance-pending.json` (initialized to `[]`) serves as an explicit async ledger if one platform ever lands a new conformance vector before its sibling port catches up. Release gates require the pending ledger to drain back to `[]`.

4. **Path-Isolated CI and Decoupled Release Tags.**
   - `.github/workflows/ci-shared.yml` runs `generate.py --check` and `check_macos_parity.py` on `ubuntu-latest` in seconds.
   - `.github/workflows/ci.yml` (`macos-26`) and `.github/workflows/ci-windows.yml` (`windows-latest`) use `paths` filters so Windows-only PRs do not burn macOS runner minutes and macOS-only PRs do not wait on Windows runners, while any change under `shared/**` triggers all three workflows.
   - Release cadences stay independent: `v*` currently triggers `.github/workflows/release.yml` to publish macOS DMG + Sparkle EdDSA artifacts (reserving `macos-v*` as an optional future alias), whereas `win-v*` triggers `.github/workflows/release-windows.yml` to publish Windows Velopack + Portable ZIP artifacts.

## Considered Options

- **Separate repositories (`glossa-macos` and `glossa-windows`).** Rejected because prompt refinements, theme tuning, and SSE/security regression vectors drift rapidly across repos without atomic shared PRs.
- **Shared Rust or C++ core library via Swift/C# FFI.** Rejected because Glossa's pure domain logic (`SentenceLocator`, `TranslationCache`, `SSEParser`, `TargetLanguageRule`) is compact (~1.5k LOC), whereas marshaling async streams, UTF-16 string ranges, and OS-specific NLP/HTTP stacks across FFI costs more complexity than L1 codegen + L2 conformance tests.
- **Single lockstep release tag for both OSes.** Rejected because hotfixes to platform-specific OS hooks (`CGEventTap` vs. `WH_KEYBOARD_LL`, Sparkle vs. Velopack) must ship immediately without forcing a no-op update onto users of the other OS.

## Consequences

- Updating a shared color token, common UI string, or prompt template edits `shared/**/*.json` followed by `python3 shared/scripts/generate.py`, verified automatically by `ci-shared.yml`.
- Domain bug fixes add a vector to `shared/conformance/*.json` so both platforms inherit the regression test.

## Implementation snapshot

See the [cross-platform monorepo snapshot](../architecture/2026-12-16-cross-platform-monorepo.md) for the full component and relationship tables across `shared/`, macOS, and Windows.

The [Windows update snapshot](../architecture/2026-12-18-windows-updates.md) shows how Windows publishes and verifies releases independently of the macOS feed.
