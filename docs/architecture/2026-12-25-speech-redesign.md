目标设计快照，写于 2026-12-25，不随代码更新；与代码冲突时以代码为准，并报告不一致。

# Glossa Speech System First-Principles Redesign Snapshot

## Components

| Name | Type | Responsibility (One Sentence) | Code Path |
| --- | --- | --- | --- |
| SpeechContracts | Shared JSON & Generator | Defines cross-platform speech pack descriptors (URL, exact bytes, SHA-256), defaults, UI strings, and conformance vectors. | `shared/engines/defaults.json`, `shared/conformance/speech-rules.json`, `shared/strings/*.json`, `shared/scripts/generate.py` |
| SpeechDomain | Core Types (`GlossaCore` / `Glossa.Core`) | Models speech backends, voice packs, requests, playback speed, preferences, and privacy opt-in flags with zero platform/network dependencies. | `Sources/GlossaCore/Speech.swift`, `windows/src/Glossa.Core/Speech.cs` |
| SpeechTextFrontEnd | Core Pure Logic (`GlossaCore` / `Glossa.Core`) | Normalizes OCR artifacts, numbers, times, currencies, shortcuts, and alphanumeric codes per host language, segments code-switching spans, and splits long text into streaming clauses. | `Sources/GlossaCore/SpeechTextFrontEnd.swift`, `windows/src/Glossa.Core/SpeechTextFrontEnd.cs` |
| SpeechAudioCache | Core In-Memory Cache (`GlossaCore` / `Glossa.Core`) | Caches synthesized PCM clips transiently in RAM (bounded bytes & TTL, never persisted to disk) and retires entries on voice/engine/speed changes. | `Sources/GlossaCore/SpeechAudioCache.swift`, `windows/src/Glossa.Core/SpeechAudioCache.cs` |
| SpeechPackManager | Engine Asset Manager (`GlossaEngines` / `Glossa.Engines`) | Downloads, SHA-256 verifies, extracts, and removes on-demand offline neural voice packs (Matcha zh-en 133 MB default, Piper per-language packs, optional Kokoro v1.0 fp32 350 MB) and sherpa-onnx v1.12.40 runtime libraries. | `Sources/GlossaEngines/SpeechPackManager.swift`, `windows/src/Glossa.Engines/SpeechPackManager.cs` |
| SherpaOnnxSpeechEngine | Local Neural TTS Engine (`GlossaEngines` / `Glossa.Engines`) | Dynamically loads verified `sherpa-onnx v1.12.40` C-API (`dlopen` on macOS, P/Invoke on Windows) to stream PCM chunks from Matcha, Kokoro, or Piper with zero Xcode dependency and instant cancellation. | `Sources/GlossaEngines/SherpaOnnxSpeechEngine.swift`, `windows/src/Glossa.Engines/SherpaOnnxSpeechEngine.cs` |
| CloudSpeechEngine | Opt-In Cloud TTS Engine (`GlossaEngines` / `Glossa.Engines`) | Synthesizes speech via user-authorized Gemini (`gemini-3.8-flash-lite-tts`), Google Cloud Chirp 3 HD, or OpenAI-compatible `/v1/audio/speech` reusing existing secrets, enforcing 5 s first-audio timeout and local fallback. | `Sources/GlossaEngines/CloudSpeechEngine.swift`, `windows/src/Glossa.Engines/CloudSpeechEngine.cs` |
| SystemSpeechFallback | OS Native Fallback (`Glossa` / `Glossa.Capture`) | Provides zero-download offline speech via `AVSpeechSynthesizer` (macOS, without `warmUp` teardown hack) and official WinRT `Windows.Media.SpeechSynthesis` OneCore COM interop (Windows, replacing SAPI 5). | `Sources/Glossa/SpeechPlayback.swift`, `windows/src/Glossa.Capture/WinRtSpeechFallback.cs` |
| StreamingPcmPlayer | Platform Audio Output (`Glossa` / `Glossa.Capture`) | Streams 24 kHz / 22.05 kHz / 16 kHz PCM buffers through `AVAudioEngine` (macOS) or `waveOut` / WASAPI (Windows) with 0.75×/1.0× speed support and 20 ms click-free fade-out on stop. | `Sources/Glossa/SpeechAudioPlayer.swift`, `windows/src/Glossa.Capture/PcmAudioPlayer.cs` |
| SpeechCoordinator & UI | App Controller & Views (`Glossa` / `Glossa.App`) | Orchestrates single-active playback across popover, image workspace, and settings; exposes keyboard shortcuts, 0.75× slow shadowing toggle, select-to-read, offline pack management, and opt-in cloud speech toggle. | `Sources/Glossa/SpeechPlayback.swift`, `Sources/Glossa/SpeechButton.swift`, `Sources/Glossa/SpeechSettings.swift`, `windows/src/Glossa.App/` |

## Relationships

| Source | Target | Action | Protocol / Data |
| --- | --- | --- | --- |
| SpeechCoordinator & UI | SpeechTextFrontEnd | Normalizes text and splits long paragraphs into clauses | `SpeechRequest` → `[SpeechChunk]` (`String`, `SpeechLanguageTag`) |
| SpeechCoordinator & UI | SpeechAudioCache | Looks up or stores transient synthesized PCM buffers | `(textBytes, language, engineID, voiceID, rateBucket)` → `SpeechAudioClip` (RAM only, TTL 120 s) |
| SpeechCoordinator & UI | CloudSpeechEngine | Requests audio only when user explicitly enabled cloud speech | HTTPS SSE (`generativelanguage.googleapis.com`), REST (`texttospeech.googleapis.com`), or OpenAI-compatible `/v1/audio/speech` → PCM stream |
| CloudSpeechEngine | SherpaOnnxSpeechEngine | Falls back on 5 s timeout, 401/402/429, or network error | `SpeechEngineError` → fallback synthesis + user notice |
| SpeechCoordinator & UI | SherpaOnnxSpeechEngine | Streams local neural audio chunks when offline pack is installed | In-process C-API (`dlopen` / P/Invoke) → `AsyncThrowingStream<SpeechAudioChunk>` |
| SherpaOnnxSpeechEngine | SpeechPackManager | Resolves verified model directory and runtime library path | Local filesystem paths under app support / `%LOCALAPPDATA%\Glossa\models\speech\` |
| SpeechPackManager | GitHub Releases | Downloads on-demand neural voice packs and runtime archives | HTTPS-only (≤ 5 redirects) + exact byte-length & SHA-256 verification |
| SpeechCoordinator & UI | SystemSpeechFallback | Falls back silently when no offline neural pack is installed | `AVSpeechSynthesizer` (macOS) / WinRT `Windows.Media.SpeechSynthesis` COM (Windows) |
| SpeechCoordinator & UI | StreamingPcmPlayer | Schedules PCM chunks and enforces instant click-free stop | Float32/Int16 PCM frames → `AVAudioEngine` / Win32 `waveOut` |
| SpeechContracts | SpeechDomain & Tests | Generates constants/strings and validates cross-platform parity | `shared/scripts/generate.py` & `shared/conformance/speech-rules.json` |
