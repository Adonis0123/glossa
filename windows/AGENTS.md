# windows/AGENTS.md

Glossa for Windows is a native C# / .NET 10 + WPF system-tray translator. Read `../GLOSSARY.md` for terms, `../docs/windows/spec.md` for Windows v1 behavior, and `../docs/adr/` (especially ADR 0001, ADR 0002, ADR 0004, and ADR 0006) for decisions you must not undo.

## Build and test

- Requires the .NET 10 SDK (`dotnet --version` `10.0.*`). Build and test `windows/Glossa.sln` with `dotnet build` and `dotnet test`.
- If two agents or processes build concurrently, or when building from a cross-OS mount (such as WSL2 invoking Windows `dotnet.exe`), pass an isolated native-filesystem `--artifacts-path` (for example `--artifacts-path "$TEMP\glossa-build-<name>"`) so `obj/` and `bin/` never collide.
- When invoking Windows executables (`dotnet.exe`, `powershell.exe`, `cmd.exe`, or `Glossa.exe`) from a non-interactive POSIX shell or WSL2 session, always redirect standard input from `/dev/null` (`</dev/null`) and wrap with `timeout` so interop never blocks waiting on stdin.
- Shared L1 contracts under `windows/src/Glossa.Core/Generated/` (`ThemeTokens.g.cs`, `UIStrings.g.cs`, `EngineDefaults.g.cs`) are generated from `shared/{tokens,strings,engines}/*.json`. Never hand-edit `Generated/*.g.cs`; update `shared/` and run `python3 shared/scripts/generate.py`, then verify `python3 shared/scripts/generate.py --check` and `python3 shared/scripts/check_macos_parity.py`.
- Execute 100% of cross-platform L2 vectors in `shared/conformance/*.json` via `Glossa.Core.Tests` and `Glossa.Engines.Tests`. Keep `windows/conformance-pending.json` at `[]` before shipping.
- For interactive preview and deterministic UI verification without touching real user preferences, secrets, tray state, or clipboard:
  - `powershell -ExecutionPolicy Bypass -File windows/scripts/preview.ps1 -Scene <scene> [-Dark] [-Theme indigo|teal|sky]` launches a single-instance `--stubs --preview` window.
  - `powershell -ExecutionPolicy Bypass -File windows/scripts/screenshots.ps1` batch-renders all preview scenes across Light and Dark appearances and all three Accent Themes (`indigo`, `teal`, `sky`) via `--snapshot` into `windows/build/screenshots/` without stealing desktop focus. Inspect the rendered PNGs after any user-visible UI change.
- `windows/scripts/pack.ps1` publishes Velopack installer artifacts and the Portable ZIP for `win-v*` releases.

## Module boundaries

| Project | Target | Owns | May reference |
|---|---|---|---|
| `Glossa.Core` | `net10.0` | Domain types, generated L1 contracts (`Glossa.Core.Generated`), language routing, sentence locator, byte-exact cache, translator fallback orchestration | BCL (`System.*`) only — no WPF or Win32 dependencies |
| `Glossa.Engines` | `net10.0-windows` | One adapter per Translation Engine (`MarianOnnxTranslator` quantized MarianMT/Opus-MT ONNX CPU inference + `BergamotPackManager`, ChatGPT, API Key, Claude Code, Google Cloud, Gemini), `SseParser`, `SafeHttp`, DPAPI secret storage, `EngineTrialRunner` | `Glossa.Core`, `Microsoft.ML.OnnxRuntime`, `System.Security.Cryptography.ProtectedData`, `System.Net.Http` |
| `Glossa.Capture` | `net10.0-windows` | `WH_KEYBOARD_LL` + async focus cache, UIPI detection, UIA hover/selection, lossless `Ctrl+C` (`ExcludeClipboardContentFromMonitorProcessing`), `PerMonitorV2` screen freeze (WGC / GDI), PP-OCRv5 Mobile ONNX (`RapidOcrOnnxEngine`) + WinRT `Windows.Media.Ocr` fallback, local speech synthesis | `Glossa.Core`, Win32 / UI Automation / `Microsoft.ML.OnnxRuntime` / `System.Speech` |
| `Glossa.App` | `net10.0-windows` (`WinExe`, WPF) | Composition root, system tray, non-activating `PopoverWindow`, `RegionPickerOverlay`, `ImageWorkspaceWindow`, `SettingsWindow`, `OnboardingWindow`, Velopack + Ed25519 updater, `--preview`/`--snapshot` CLI | `Glossa.Core`, `Glossa.Engines`, `Glossa.Capture`, WPF, Velopack |

`Glossa.Engines` and `Glossa.Capture` never reference each other; `Glossa.App` wires them together.

## Rules

- Engines use only access the provider officially permits (ADR 0002). Never read, copy, or import another application's credentials or session tokens. Keep the Gemini API key in the `x-goog-api-key` header (never in query parameters), disable automatic HTTP redirects (`AllowAutoRedirect = false`), and run unmodified `claude.exe` with `CreateNoWindow = true` and UTF-8 without BOM.
- Nothing leaves the PC except requests to the engine the user picked and the release update feed. No telemetry, no translation or screenshot history on disk.
- Secrets go through `DpapiSecretStore` (`ProtectedData.Protect` with `DataProtectionScope.CurrentUser` + entropy in `%LOCALAPPDATA%\Glossa\secrets.dat`); `Settings` JSON holds only non-secret values.
- Temporary clipboard probing must guard `GetClipboardSequenceNumber()` before and after restoration (ADR 0004) and set `ExcludeClipboardContentFromMonitorProcessing`, `CanIncludeInClipboardHistory`, and `CanUploadToCloudClipboard` so `Win+V` Clipboard History and Cloud Clipboard stay untouched.
- Use `Glossa.Core.Generated.ThemeTokens` and `UIStrings` across all WPF views. Mist Indigo is the default; verify Teal, Sky Blue, and Windows High Contrast too, keeping green success feedback distinct from primary accent colors.
- Comment baseline (`CI Comments`): do not add code-restating or history comments; every needed full-line comment block must carry `WHY:`, `HACK(<issue>)`, or `ADR-<n>`. Before pushing, run `python3 scripts/check-prepush.py` from the repository root in addition to `dotnet test`.
- Keep local absolute paths, private directories, and personal tool configuration out of the public repository.
