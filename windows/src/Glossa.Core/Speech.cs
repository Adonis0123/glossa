using Glossa.Core.Generated;

namespace Glossa.Core;

public enum SpeechBackendKind
{
    System,
    LocalNeural,
    Cloud,
}

public enum SpeechCloudProvider
{
    Gemini,
    GoogleCloud,
    OpenAiCompatible,
}

public sealed record SpeechPackStatus(
    SpeechPackData Pack,
    bool IsInstalled,
    long InstalledBytes,
    string Directory);

public sealed record NeuralVoiceOption(
    string Id,
    string Name,
    string Language,
    int SpeakerId,
    string PackId);

public sealed record SpeechSynthesisRequest(
    string Text,
    string Language,
    string? VoiceId = null,
    double Speed = EngineDefaults.SpeechDefaultSpeed,
    string? PackId = null);

public sealed record SpeechAudioChunk(float[] Samples, int SampleRate);

public sealed record SpeechAudioClip(float[] Samples, int SampleRate)
{
    public int ByteCount => Samples.Length * sizeof(float);
}

public sealed class SpeechEngineException : Exception
{
    public string Code { get; }

    public SpeechEngineException(string code, string message, Exception? inner = null)
        : base(message, inner)
    {
        Code = code;
    }
}

public interface ISpeechSynthesizer
{
    SpeechBackendKind Backend { get; }
    IAsyncEnumerable<SpeechAudioChunk> SynthesizeAsync(SpeechSynthesisRequest request, CancellationToken ct = default);
}

public interface ISpeechPackManager
{
    IReadOnlyList<string> InstalledPackIds();
    IReadOnlyList<SpeechPackStatus> GetStatuses();
    Task<SpeechPackStatus> InstallPackAsync(string packId, IProgress<double>? progress = null, CancellationToken ct = default);
    void RemovePack(string packId);
}

public sealed record SpeechRoutePlan(
    SpeechBackendKind Primary,
    SpeechBackendKind? Fallback,
    string? NeuralPackId,
    bool AllowNetwork);

public static class SpeechCatalog
{
    public const string DefaultPackId = "matcha-zh-en";
    public const string HighFidelityPackId = "kokoro-v1_0";

    public static readonly IReadOnlyList<NeuralVoiceOption> KokoroVoices =
    [
        new("kokoro:af_heart", "Heart (US)", "en-US", 3, HighFidelityPackId),
        new("kokoro:af_bella", "Bella (US)", "en-US", 2, HighFidelityPackId),
        new("kokoro:am_michael", "Michael (US)", "en-US", 16, HighFidelityPackId),
        new("kokoro:bf_emma", "Emma (UK)", "en-GB", 21, HighFidelityPackId),
        new("kokoro:bm_daniel", "Daniel (UK)", "en-GB", 24, HighFidelityPackId),
        new("kokoro:zf_xiaoxiao", "Xiaoxiao (ZH)", "zh-CN", 47, HighFidelityPackId),
        new("kokoro:zf_xiaoyi", "Xiaoyi (ZH)", "zh-CN", 48, HighFidelityPackId),
        new("kokoro:zm_yunxi", "Yunxi (ZH)", "zh-CN", 50, HighFidelityPackId),
    ];

    public static SpeechPackData? FindPack(string? id)
    {
        if (string.IsNullOrWhiteSpace(id)) return null;
        return EngineDefaults.SpeechOfflinePacks.FirstOrDefault(p =>
            string.Equals(p.Id, id, StringComparison.OrdinalIgnoreCase));
    }

    public static bool PackSupportsLanguage(SpeechPackData pack, string language)
    {
        string normalized = SpeechTextFrontEnd.NormalizedLanguagePrefix(language);
        foreach (string lang in pack.Languages)
        {
            string candidate = SpeechTextFrontEnd.NormalizedLanguagePrefix(lang);
            if (string.Equals(candidate, normalized, StringComparison.OrdinalIgnoreCase) ||
                (candidate.StartsWith("zh", StringComparison.OrdinalIgnoreCase) &&
                 normalized.StartsWith("zh", StringComparison.OrdinalIgnoreCase)))
            {
                return true;
            }
        }
        return false;
    }

    public static int DefaultKokoroSpeakerId(string language, string? preferredVoiceId = null)
    {
        if (!string.IsNullOrWhiteSpace(preferredVoiceId))
        {
            var match = KokoroVoices.FirstOrDefault(v =>
                string.Equals(v.Id, preferredVoiceId, StringComparison.OrdinalIgnoreCase));
            if (match is not null) return match.SpeakerId;
        }
        string lower = (language ?? string.Empty).ToLowerInvariant();
        if (lower.StartsWith("zh", StringComparison.Ordinal)) return 47;
        if (lower == "en-gb") return 21;
        return 3;
    }

    public static string BackendProtocolName(SpeechBackendKind kind) => kind switch
    {
        SpeechBackendKind.LocalNeural => "localNeural",
        SpeechBackendKind.Cloud => "cloud",
        _ => "system",
    };
}

public static class SpeechRoutingPolicy
{
    public static SpeechRoutePlan Plan(
        bool cloudSpeechEnabled,
        bool cloudProviderReady,
        IReadOnlyList<string> installedPackIds,
        string? preferredPackId,
        string language)
    {
        string? neuralPack = ResolveNeuralPack(installedPackIds, preferredPackId, language);
        // WHY: Never transmit text off-device unless cloud speech was explicitly enabled by the user.
        if (cloudSpeechEnabled && cloudProviderReady)
        {
            return new SpeechRoutePlan(
                Primary: SpeechBackendKind.Cloud,
                Fallback: neuralPack is not null ? SpeechBackendKind.LocalNeural : SpeechBackendKind.System,
                NeuralPackId: neuralPack,
                AllowNetwork: true);
        }

        if (neuralPack is not null)
        {
            return new SpeechRoutePlan(
                Primary: SpeechBackendKind.LocalNeural,
                Fallback: SpeechBackendKind.System,
                NeuralPackId: neuralPack,
                AllowNetwork: false);
        }

        return new SpeechRoutePlan(
            Primary: SpeechBackendKind.System,
            Fallback: null,
            NeuralPackId: null,
            AllowNetwork: false);
    }

    public static string? ResolveNeuralPack(
        IReadOnlyList<string> installedPackIds,
        string? preferredPackId,
        string language)
    {
        var installed = new HashSet<string>(installedPackIds, StringComparer.OrdinalIgnoreCase);
        if (!string.IsNullOrWhiteSpace(preferredPackId) &&
            installed.Contains(preferredPackId) &&
            SpeechCatalog.FindPack(preferredPackId) is { } preferred &&
            SpeechCatalog.PackSupportsLanguage(preferred, language))
        {
            return preferred.Id;
        }

        foreach (var pack in EngineDefaults.SpeechOfflinePacks)
        {
            if (installed.Contains(pack.Id) && SpeechCatalog.PackSupportsLanguage(pack, language))
            {
                return pack.Id;
            }
        }

        return null;
    }
}
