# windows/AGENTS.md

Keyling for Windows is a native C# / .NET 10 + WPF system-tray translator. Read `../docs/windows/spec.md` for Windows v1 behaviour. Before you finish, run `python3 scripts/check-agent-rules.py` and `python3 scripts/check-prepush.py` from the repository root as well as `dotnet test`; CI runs the same checks and each failure says how to fix it.

## Build and test

- Requires the .NET 10 SDK (`dotnet --version` `10.0.*`). Build and test `windows/Glossa.sln` with `dotnet build` and `dotnet test`.
- If two agents or processes build at once, or you build from a cross-OS mount (such as WSL2 calling Windows `dotnet.exe`), pass an isolated native-filesystem `--artifacts-path` (for example `--artifacts-path "$TEMP\glossa-build-<name>"`) so `obj/` and `bin/` never collide.
- When calling Windows executables (`dotnet.exe`, `powershell.exe`, `cmd.exe` or `Glossa.exe`) from a non-interactive POSIX shell or WSL2, redirect stdin from `/dev/null` and wrap the call in `timeout`, so interop never waits on stdin.
- Change shared contracts in `shared/` and run `python3 shared/scripts/generate.py`; never edit `Generated/*.g.cs`.
- Preview without touching real preferences, secrets, tray state or clipboard: `powershell -ExecutionPolicy Bypass -File windows/scripts/preview.ps1 -Scene <scene> [-Dark] [-Theme amber|blue|green|neutral]`. After a user-visible UI change, run `windows/scripts/screenshots.ps1` and inspect the PNGs in `windows/build/screenshots/`.
- For live interactive desktop testing on Windows, NEVER launch a framework-dependent `dotnet build` `Glossa.exe` directly (it triggers a `.NET 10 Desktop Runtime` download dialog when `.NET 10` is installed per-user under `%USERPROFILE%\.dotnet`). Always run `powershell -ExecutionPolicy Bypass -File windows/scripts/run-dev.ps1` (publishes `--self-contained true` and verifies `coreclr.dll` plus the production mutex) or `windows/scripts/install-dev.ps1`.
- `windows/scripts/pack.ps1` publishes the Velopack installer and Portable ZIP for `win-v*` releases.

## Rules no check catches

- Engines use only access the provider officially permits. Never read, copy or import another application's credentials or session tokens.
- Nothing leaves the PC except requests to the engine the user picked and the release update feed. No telemetry, and no translation or screenshot history on disk.
- Secrets go through `DpapiSecretStore`; `Settings` JSON holds only non-secret values.
- Temporary clipboard probing checks `GetClipboardSequenceNumber()` before and after restoring and marks its writes so `Win+V` history and Cloud Clipboard stay untouched. A copy the user asked for is not a probe.
- WPF views use `Glossa.Core.Generated.ThemeTokens` and `UIStrings`. Verify Keyling Yellow, Arc Blue, Arc Emerald, Arc Charcoal and Windows High Contrast, and keep success feedback distinct from primary accents.
