using System.IO;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Threading.Channels;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.Engines;

// WHY: Dynamically bind sherpa-onnx v1.12.40 C-API without shipping any native model binaries in the installer.
public sealed class SherpaOnnxSpeechEngine : ISpeechSynthesizer, IDisposable
{
    public SpeechBackendKind Backend => SpeechBackendKind.LocalNeural;

    private readonly SpeechPackManager _packManager;
    private readonly object _lock = new();
    private NativeBindings? _native;
    private string? _activePackId;
    private nint _activeSession;
    private int _activeSampleRate = 24000;
    private bool _disposed;

    public SherpaOnnxSpeechEngine(SpeechPackManager? packManager = null)
    {
        _packManager = packManager ?? new SpeechPackManager();
    }

    public void UnloadSession()
    {
        lock (_lock)
        {
            if (_activeSession != 0 && _native is not null)
            {
                _native.DestroyTts(_activeSession);
            }
            _activeSession = 0;
            _activePackId = null;
        }
    }

    public async IAsyncEnumerable<SpeechAudioChunk> SynthesizeAsync(
        SpeechSynthesisRequest request,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(request);
        string? packId = request.PackId ?? SpeechRoutingPolicy.ResolveNeuralPack(
            _packManager.InstalledPackIds(), preferredPackId: null, language: request.Language);
        if (string.IsNullOrWhiteSpace(packId) || SpeechCatalog.FindPack(packId) is not { } pack)
        {
            throw new SpeechEngineException("not_installed", "No matching offline speech pack is installed.");
        }

        var channel = Channel.CreateUnbounded<SpeechAudioChunk>(new UnboundedChannelOptions
        {
            SingleReader = true,
            SingleWriter = true,
        });

        _ = Task.Run(() =>
        {
            try
            {
                var (native, session, sampleRate) = AcquireSession(pack);
                string normalized = SpeechTextFrontEnd.Normalize(request.Text, request.Language);
                var chunks = SpeechTextFrontEnd.ChunkForStreaming(normalized, request.Language);
                int sid = pack.Kind == "kokoro"
                    ? SpeechCatalog.DefaultKokoroSpeakerId(request.Language, request.VoiceId)
                    : 0;
                float speed = (float)Math.Clamp(request.Speed, 0.5, 2.0);

                SherpaCallback callback = (samplesPtr, count, _) =>
                {
                    if (ct.IsCancellationRequested) return 0;
                    if (samplesPtr != 0 && count > 0)
                    {
                        float[] buffer = new float[count];
                        Marshal.Copy(samplesPtr, buffer, 0, count);
                        channel.Writer.TryWrite(new SpeechAudioChunk(buffer, sampleRate));
                    }
                    return ct.IsCancellationRequested ? 0 : 1;
                };

                for (int i = 0; i < chunks.Count; i++)
                {
                    ct.ThrowIfCancellationRequested();
                    nint textPtr = Marshal.StringToCoTaskMemUTF8(chunks[i]);
                    try
                    {
                        nint audioPtr = native.GenerateWithCallback(session, textPtr, sid, speed, callback, 0);
                        if (audioPtr != 0)
                        {
                            native.DestroyAudio(audioPtr);
                        }
                        else if (!ct.IsCancellationRequested)
                        {
                            throw new SpeechEngineException("synthesis_failed", "sherpa-onnx returned null audio.");
                        }
                    }
                    finally
                    {
                        Marshal.FreeCoTaskMem(textPtr);
                    }

                    if (i + 1 < chunks.Count && !ct.IsCancellationRequested)
                    {
                        int pauseSamples = Math.Max(1, (int)(sampleRate * 0.06));
                        channel.Writer.TryWrite(new SpeechAudioChunk(new float[pauseSamples], sampleRate));
                    }
                }

                GC.KeepAlive(callback);
                channel.Writer.TryComplete();
            }
            catch (OperationCanceledException)
            {
                channel.Writer.TryComplete();
            }
            catch (Exception ex)
            {
                channel.Writer.TryComplete(ex);
            }
        }, ct);

        await foreach (var chunk in channel.Reader.ReadAllAsync(ct).ConfigureAwait(false))
        {
            yield return chunk;
        }
    }

    private (NativeBindings Native, nint Session, int SampleRate) AcquireSession(SpeechPackData pack)
    {
        lock (_lock)
        {
            ObjectDisposedException.ThrowIf(_disposed, this);
            if (_native is not null && _activeSession != 0 &&
                string.Equals(_activePackId, pack.Id, StringComparison.OrdinalIgnoreCase) &&
                _packManager.IsPackInstalled(pack.Id))
            {
                return (_native, _activeSession, _activeSampleRate);
            }

            if (_native is null)
            {
                string dllPath = _packManager.FindRuntimeLibraryPath()
                    ?? throw new SpeechEngineException("not_installed", "sherpa-onnx runtime is not installed.");
                _native = new NativeBindings(dllPath);
            }

            if (_activeSession != 0)
            {
                _native.DestroyTts(_activeSession);
                _activeSession = 0;
                _activePackId = null;
            }

            nint session = CreateSession(pack, _native);
            int sr = _native.SampleRate(session);
            _activeSession = session;
            _activePackId = pack.Id;
            _activeSampleRate = sr > 0 ? sr : 24000;
            return (_native, _activeSession, _activeSampleRate);
        }
    }

    private nint CreateSession(SpeechPackData pack, NativeBindings native)
    {
        string dir = _packManager.PackDirectory(pack.Id);
        var allocated = new List<nint>(16);

        nint AllocUtf8(string value)
        {
            nint ptr = Marshal.StringToCoTaskMemUTF8(value);
            allocated.Add(ptr);
            return ptr;
        }

        try
        {
            var config = new SherpaOnnxOfflineTtsConfig
            {
                Model = new SherpaOnnxOfflineTtsModelConfig
                {
                    NumThreads = Math.Clamp(Environment.ProcessorCount, 2, 8),
                    Debug = 0,
                    Provider = AllocUtf8("cpu"),
                },
                // WHY: Keep rule_fsts empty so Chinese number FSTs never hijack English numerals; Glossa.Core normalizes text.
                RuleFsts = AllocUtf8(string.Empty),
                MaxNumSentences = 1,
                RuleFars = AllocUtf8(string.Empty),
                SilenceScale = 0.2f,
            };

            if (pack.Kind == "matcha")
            {
                string am = SpeechPackManager.FindFile(dir, "model-steps-3.onnx")
                    ?? throw new SpeechEngineException("not_installed", "Missing Matcha acoustic model.");
                string voc = SpeechPackManager.FindFile(dir, "vocos-16khz-univ.onnx")
                    ?? throw new SpeechEngineException("not_installed", "Missing Vocos vocoder.");
                string tokens = SpeechPackManager.FindFile(dir, "tokens.txt")
                    ?? throw new SpeechEngineException("not_installed", "Missing Matcha tokens.");
                string lexicon = SpeechPackManager.FindFile(dir, "lexicon.txt")
                    ?? throw new SpeechEngineException("not_installed", "Missing Matcha lexicon.");
                string dataDir = Path.Combine(Path.GetDirectoryName(am) ?? dir, "espeak-ng-data");
                config.Model.Matcha = new SherpaOnnxOfflineTtsMatchaModelConfig
                {
                    AcousticModel = AllocUtf8(am),
                    Vocoder = AllocUtf8(voc),
                    Lexicon = AllocUtf8(lexicon),
                    Tokens = AllocUtf8(tokens),
                    DataDir = AllocUtf8(Directory.Exists(dataDir) ? dataDir : string.Empty),
                    NoiseScale = 0.667f,
                    LengthScale = 1.0f,
                    DictDir = AllocUtf8(string.Empty),
                };
            }
            else if (pack.Kind == "kokoro")
            {
                string model = SpeechPackManager.FindFile(dir, "model.onnx")
                    ?? SpeechPackManager.FindFile(dir, "model.int8.onnx")
                    ?? throw new SpeechEngineException("not_installed", "Missing Kokoro model.");
                string voices = SpeechPackManager.FindFile(dir, "voices.bin")
                    ?? throw new SpeechEngineException("not_installed", "Missing Kokoro voices.bin.");
                string tokens = SpeechPackManager.FindFile(dir, "tokens.txt")
                    ?? throw new SpeechEngineException("not_installed", "Missing Kokoro tokens.txt.");
                string modelDir = Path.GetDirectoryName(model) ?? dir;
                string dataDir = Path.Combine(modelDir, "espeak-ng-data");
                var lexicons = new[] { Path.Combine(modelDir, "lexicon-us-en.txt"), Path.Combine(modelDir, "lexicon-zh.txt") }
                    .Where(File.Exists);
                config.Model.Kokoro = new SherpaOnnxOfflineTtsKokoroModelConfig
                {
                    Model = AllocUtf8(model),
                    Voices = AllocUtf8(voices),
                    Tokens = AllocUtf8(tokens),
                    DataDir = AllocUtf8(Directory.Exists(dataDir) ? dataDir : string.Empty),
                    LengthScale = 1.0f,
                    DictDir = AllocUtf8(string.Empty),
                    Lexicon = AllocUtf8(string.Join(",", lexicons)),
                    Lang = AllocUtf8(string.Empty),
                };
            }
            else
            {
                string model = SpeechPackManager.FindFirstFileWithSuffix(dir, ".onnx")
                    ?? throw new SpeechEngineException("not_installed", "Missing Piper ONNX model.");
                string tokens = SpeechPackManager.FindFile(dir, "tokens.txt")
                    ?? throw new SpeechEngineException("not_installed", "Missing Piper tokens.txt.");
                string modelDir = Path.GetDirectoryName(model) ?? dir;
                string dataDir = Path.Combine(modelDir, "espeak-ng-data");
                string lexicon = Path.Combine(modelDir, "lexicon.txt");
                config.Model.Vits = new SherpaOnnxOfflineTtsVitsModelConfig
                {
                    Model = AllocUtf8(model),
                    Lexicon = AllocUtf8(File.Exists(lexicon) ? lexicon : string.Empty),
                    Tokens = AllocUtf8(tokens),
                    DataDir = AllocUtf8(Directory.Exists(dataDir) ? dataDir : string.Empty),
                    NoiseScale = 0.667f,
                    NoiseScaleW = 0.8f,
                    LengthScale = 1.0f,
                    DictDir = AllocUtf8(string.Empty),
                };
            }

            nint session = native.CreateTts(ref config);
            if (session == 0)
            {
                throw new SpeechEngineException("synthesis_failed", $"Failed to initialize sherpa-onnx pack '{pack.Id}'.");
            }
            return session;
        }
        finally
        {
            foreach (nint ptr in allocated) Marshal.FreeCoTaskMem(ptr);
        }
    }

    public void Dispose()
    {
        lock (_lock)
        {
            if (_disposed) return;
            _disposed = true;
            if (_activeSession != 0 && _native is not null)
            {
                _native.DestroyTts(_activeSession);
            }
            _activeSession = 0;
            _activePackId = null;
            _native?.Dispose();
            _native = null;
        }
    }

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int SherpaCallback(nint samples, int n, nint arg);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate nint CreateOfflineTtsDelegate(ref SherpaOnnxOfflineTtsConfig config);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate void DestroyOfflineTtsDelegate(nint tts);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int OfflineTtsSampleRateDelegate(nint tts);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate nint OfflineTtsGenerateWithCallbackWithArgDelegate(
        nint tts, nint text, int sid, float speed, SherpaCallback callback, nint arg);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate void DestroyGeneratedAudioDelegate(nint audio);

    private sealed class NativeBindings : IDisposable
    {
        private readonly nint _ortHandle;
        private readonly nint _sherpaHandle;
        public readonly CreateOfflineTtsDelegate CreateTts;
        public readonly DestroyOfflineTtsDelegate DestroyTts;
        public readonly OfflineTtsSampleRateDelegate SampleRate;
        public readonly OfflineTtsGenerateWithCallbackWithArgDelegate GenerateWithCallback;
        public readonly DestroyGeneratedAudioDelegate DestroyAudio;

        public NativeBindings(string cApiDllPath)
        {
            string? dir = Path.GetDirectoryName(cApiDllPath);
            if (!string.IsNullOrEmpty(dir))
            {
                string ortPath = Path.Combine(dir, "onnxruntime.dll");
                if (File.Exists(ortPath))
                {
                    NativeLibrary.TryLoad(ortPath, out _ortHandle);
                }
            }

            _sherpaHandle = NativeLibrary.Load(cApiDllPath);
            CreateTts = Load<CreateOfflineTtsDelegate>("SherpaOnnxCreateOfflineTts");
            DestroyTts = Load<DestroyOfflineTtsDelegate>("SherpaOnnxDestroyOfflineTts");
            SampleRate = Load<OfflineTtsSampleRateDelegate>("SherpaOnnxOfflineTtsSampleRate");
            GenerateWithCallback = Load<OfflineTtsGenerateWithCallbackWithArgDelegate>("SherpaOnnxOfflineTtsGenerateWithCallbackWithArg");
            DestroyAudio = Load<DestroyGeneratedAudioDelegate>("SherpaOnnxDestroyOfflineTtsGeneratedAudio");
        }

        private T Load<T>(string symbol) where T : Delegate
        {
            nint addr = NativeLibrary.GetExport(_sherpaHandle, symbol);
            return Marshal.GetDelegateForFunctionPointer<T>(addr);
        }

        public void Dispose()
        {
            if (_sherpaHandle != 0) NativeLibrary.Free(_sherpaHandle);
            if (_ortHandle != 0) NativeLibrary.Free(_ortHandle);
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SherpaOnnxOfflineTtsVitsModelConfig
    {
        public nint Model, Lexicon, Tokens, DataDir;
        public float NoiseScale, NoiseScaleW, LengthScale;
        public nint DictDir;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SherpaOnnxOfflineTtsMatchaModelConfig
    {
        public nint AcousticModel, Vocoder, Lexicon, Tokens, DataDir;
        public float NoiseScale, LengthScale;
        public nint DictDir;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SherpaOnnxOfflineTtsKokoroModelConfig
    {
        public nint Model, Voices, Tokens, DataDir;
        public float LengthScale;
        public nint DictDir, Lexicon, Lang;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SherpaOnnxOfflineTtsKittenModelConfig
    {
        public nint Model, Voices, Tokens, DataDir;
        public float LengthScale;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SherpaOnnxOfflineTtsZipvoiceModelConfig
    {
        public nint Tokens, Encoder, Decoder, Vocoder, DataDir, Lexicon;
        public float FeatScale, TShift, TargetRms, GuidanceScale;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SherpaOnnxOfflineTtsPocketModelConfig
    {
        public nint LmFlow, LmMain, Encoder, Decoder, TextConditioner, VocabJson, TokenScoresJson;
        public int VoiceEmbeddingCacheCapacity;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SherpaOnnxOfflineTtsSupertonicModelConfig
    {
        public nint DurationPredictor, TextEncoder, VectorEstimator, Vocoder, TtsJson, UnicodeIndexer, VoiceStyle;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SherpaOnnxOfflineTtsModelConfig
    {
        public SherpaOnnxOfflineTtsVitsModelConfig Vits;
        public int NumThreads;
        public int Debug;
        public nint Provider;
        public SherpaOnnxOfflineTtsMatchaModelConfig Matcha;
        public SherpaOnnxOfflineTtsKokoroModelConfig Kokoro;
        public SherpaOnnxOfflineTtsKittenModelConfig Kitten;
        public SherpaOnnxOfflineTtsZipvoiceModelConfig Zipvoice;
        public SherpaOnnxOfflineTtsPocketModelConfig Pocket;
        public SherpaOnnxOfflineTtsSupertonicModelConfig Supertonic;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SherpaOnnxOfflineTtsConfig
    {
        public SherpaOnnxOfflineTtsModelConfig Model;
        public nint RuleFsts;
        public int MaxNumSentences;
        public nint RuleFars;
        public float SilenceScale;
    }
}
