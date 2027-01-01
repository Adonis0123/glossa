using System.IO;
using Glossa.App.Imaging;
using Glossa.Core;

namespace Glossa.App;

public enum AppearancePreference
{
    System,
    Light,
    Dark
}

public sealed record CliOptions
{
    public static readonly IReadOnlySet<string> SupportedScenes = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
    {
        "tray-menu",
        "tray-menu-ready",
        "right-click-bar",
        "region-picker",
        "settings-shortcuts",
        "settings-screenshots",
        "settings-privacy",
        "settings-read-aloud",
        "settings-updates",
        "popover-hover",
        "popover-draft",
        "popover-paste",
        "popover-fallback",
        "popover-error",
        "writing-working",
        "writing-replaced",
        "writing-restored",
        "writing-kept",
        "writing-hint",
        "image-translate",
        "capture-text",
        "settings-general",
        "settings-engines",
        "settings-engines-gemini",
        "settings-engines-chatgpt",
        "settings-engines-apikey",
        "settings-engines-claude",
        "onboarding",
        "onboarding-empty",
        "onboarding-downloading",
        "onboarding-error",
        "onboarding-partial",
        "onboarding-runtime"
    };

    public bool UseStubs { get; init; }
    public string? PreviewScene { get; init; }
    public AppearancePreference Appearance { get; init; } = AppearancePreference.System;
    public bool? HighContrastOverride { get; init; }
    public ColorThemeId? ThemeOverride { get; init; }
    public InterfaceLanguageMode? LanguageOverride { get; init; }
    public string? SnapshotPath { get; init; }
    public string? BatchSnapshotsPath { get; init; }
    public double SnapshotDpi { get; init; } = 144.0;
    public bool SoftwareRender { get; init; }
    public bool IsAutostart { get; init; }
    public bool OpenSettingsOnLaunch { get; init; }
    public bool OpenEnginesOnLaunch { get; init; }
    public bool OpenComposerOnLaunch { get; init; }
    public string? OpenImagePath { get; init; }
    public bool OpenImageInTranslateMode { get; init; }
    public bool DeleteImageAfterLoad { get; init; }
    public string? TranslateTextOnLaunch { get; init; }
    public bool IsNativeMessagingHost { get; init; }
    public string? NativeMessagingOrigin { get; init; }

    public bool HasExplicitLaunchWindow =>
        OpenSettingsOnLaunch ||
        OpenEnginesOnLaunch ||
        OpenComposerOnLaunch ||
        !string.IsNullOrWhiteSpace(OpenImagePath) ||
        !string.IsNullOrWhiteSpace(TranslateTextOnLaunch);
    public bool IsBatchSnapshotMode => !string.IsNullOrWhiteSpace(BatchSnapshotsPath);
    public bool IsSnapshotMode => !string.IsNullOrWhiteSpace(SnapshotPath) || IsBatchSnapshotMode;
    public bool IsPreviewMode => UseStubs || !string.IsNullOrWhiteSpace(PreviewScene) || IsSnapshotMode;

    public static CliOptions Parse(IReadOnlyList<string> args, Func<string, string?>? envReader = null)
    {
        envReader ??= Environment.GetEnvironmentVariable;

        var useStubs = string.Equals(envReader("GLOSSA_STUBS"), "1", StringComparison.Ordinal);
        var scene = NormalizeEmpty(envReader("GLOSSA_DEBUG_SCENE"));
        var snapshot = NormalizeEmpty(envReader("GLOSSA_PREVIEW_OUTPUT"));
        string? batchSnapshots = null;
        var appearance = ParseAppearanceEnv(envReader("GLOSSA_DEBUG_DARK"));
        var theme = ParseTheme(envReader("GLOSSA_DEBUG_THEME"));
        var lang = ParseLanguage(envReader("GLOSSA_DEBUG_LANGUAGE"));
        bool? highContrast = null;
        var dpi = 144.0;
        var softwareRender = string.Equals(envReader("GLOSSA_SOFTWARE_RENDER"), "1", StringComparison.Ordinal);
        var isAutostart = false;
        var openSettings = false;
        var openEngines = false;
        var openComposer = false;
        string? openImagePath = null;
        var openImageInTranslateMode = false;
        var deleteImageAfterLoad = false;
        string? translateText = null;
        var isNativeMessaging = false;
        string? nativeMessagingOrigin = null;

        for (var i = 0; i < args.Count; i++)
        {
            var arg = args[i];
            if (string.Equals(arg, "--stubs", StringComparison.OrdinalIgnoreCase))
            {
                useStubs = true;
            }
            else if (string.Equals(arg, "--software-render", StringComparison.OrdinalIgnoreCase))
            {
                softwareRender = true;
            }
            else if (string.Equals(arg, "--autostart", StringComparison.OrdinalIgnoreCase) ||
                     string.Equals(arg, "--silent-tray", StringComparison.OrdinalIgnoreCase))
            {
                isAutostart = true;
            }
            else if (string.Equals(arg, "--open-settings", StringComparison.OrdinalIgnoreCase))
            {
                openSettings = true;
            }
            else if (string.Equals(arg, "--open-engines", StringComparison.OrdinalIgnoreCase))
            {
                openEngines = true;
            }
            else if (string.Equals(arg, "--open-composer", StringComparison.OrdinalIgnoreCase) ||
                     string.Equals(arg, "--open-translate", StringComparison.OrdinalIgnoreCase))
            {
                openComposer = true;
            }
            else if (string.Equals(arg, "--native-messaging", StringComparison.OrdinalIgnoreCase))
            {
                isNativeMessaging = true;
            }
            else if (arg.StartsWith("chrome-extension://", StringComparison.OrdinalIgnoreCase))
            {
                isNativeMessaging = true;
                nativeMessagingOrigin = arg;
            }
            else if (arg.StartsWith("--parent-window=", StringComparison.OrdinalIgnoreCase))
            {
                // WHY: Passed automatically by Chromium when launching a Native Messaging host on Windows.
            }
            else if (string.Equals(arg, "--open-image", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Count)
            {
                openImagePath = ResolveImagePath(args[++i]);
                openImageInTranslateMode = false;
            }
            else if (string.Equals(arg, "--translate-image", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Count)
            {
                openImagePath = ResolveImagePath(args[++i]);
                openImageInTranslateMode = true;
            }
            else if (string.Equals(arg, "--delete-image-after-load", StringComparison.OrdinalIgnoreCase))
            {
                deleteImageAfterLoad = true;
            }
            else if (string.Equals(arg, "--translate-text", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Count)
            {
                translateText = NormalizeEmpty(args[++i]);
            }
            else if (string.Equals(arg, "--dark", StringComparison.OrdinalIgnoreCase))
            {
                appearance = AppearancePreference.Dark;
            }
            else if (string.Equals(arg, "--light", StringComparison.OrdinalIgnoreCase))
            {
                appearance = AppearancePreference.Light;
            }
            else if (string.Equals(arg, "--high-contrast", StringComparison.OrdinalIgnoreCase))
            {
                highContrast = true;
            }
            else if (string.Equals(arg, "--preview", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Count)
            {
                scene = NormalizeScene(args[++i]);
                useStubs = true;
            }
            else if (string.Equals(arg, "--theme", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Count)
            {
                theme = ParseTheme(args[++i]) ?? throw new ArgumentException($"Unsupported theme '{args[i]}'. Use amber, blue, green, or neutral.");
            }
            else if (string.Equals(arg, "--lang", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Count)
            {
                lang = ParseLanguage(args[++i]) ?? throw new ArgumentException($"Unsupported language '{args[i]}'. Use en or zh-Hans.");
            }
            else if (string.Equals(arg, "--snapshot", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Count)
            {
                snapshot = args[++i];
                useStubs = true;
            }
            else if (string.Equals(arg, "--batch-snapshots", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Count)
            {
                batchSnapshots = args[++i];
                useStubs = true;
            }
            else if (string.Equals(arg, "--dpi", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Count)
            {
                if (double.TryParse(args[++i], out var parsedDpi) && parsedDpi is >= 72 and <= 384)
                {
                    dpi = parsedDpi;
                }
            }
            else if (!arg.StartsWith("-", StringComparison.Ordinal) &&
                     openImagePath is null &&
                     ImageFileLoader.IsSupportedImageExtension(arg))
            {
                openImagePath = ResolveImagePath(arg);
            }
        }

        if (scene is not null)
        {
            scene = NormalizeScene(scene);
            if (!SupportedScenes.Contains(scene))
            {
                throw new ArgumentException(
                    $"Unknown preview scene '{scene}'. Expected one of: {string.Join(", ", SupportedScenes)}.");
            }
        }

        if (!string.IsNullOrWhiteSpace(snapshot) && scene is null)
        {
            scene = "popover-hover";
        }

        return new CliOptions
        {
            UseStubs = useStubs,
            PreviewScene = scene,
            Appearance = appearance,
            HighContrastOverride = highContrast,
            ThemeOverride = theme,
            LanguageOverride = lang,
            SnapshotPath = snapshot,
            BatchSnapshotsPath = batchSnapshots,
            SnapshotDpi = dpi,
            SoftwareRender = softwareRender,
            IsAutostart = isAutostart,
            OpenSettingsOnLaunch = openSettings,
            OpenEnginesOnLaunch = openEngines,
            OpenComposerOnLaunch = openComposer,
            OpenImagePath = openImagePath,
            OpenImageInTranslateMode = openImageInTranslateMode,
            DeleteImageAfterLoad = deleteImageAfterLoad,
            TranslateTextOnLaunch = translateText,
            IsNativeMessagingHost = isNativeMessaging,
            NativeMessagingOrigin = nativeMessagingOrigin
        };
    }

    private static string? NormalizeEmpty(string? raw)
        => string.IsNullOrWhiteSpace(raw) ? null : raw.Trim();

    // WHY: Secondary instances may run from a different working directory than the primary tray process.
    private static string? ResolveImagePath(string? raw)
    {
        var trimmed = NormalizeEmpty(raw);
        if (trimmed is null) return null;
        try
        {
            return Path.GetFullPath(trimmed);
        }
        catch
        {
            return trimmed;
        }
    }

    private static string NormalizeScene(string raw)
        => raw.Trim().ToLowerInvariant();

    private static AppearancePreference ParseAppearanceEnv(string? raw) => raw switch
    {
        "1" or "true" => AppearancePreference.Dark,
        "0" or "false" => AppearancePreference.Light,
        _ => AppearancePreference.System
    };

    public static ColorThemeId? ParseTheme(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw))
        {
            return null;
        }

        return raw.Trim().ToLowerInvariant() switch
        {
            "blue" or "sky" or "skyblue" or "sky-blue" or "pacific-azure" or "arc-blue" or "teal" or "indigo" or "ink" or "mineral-teal" or "ceramic-slate" or "optical-jade" => ColorThemeId.Blue,
            "green" or "arc-emerald" => ColorThemeId.Green,
            "neutral" or "charcoal" or "arc-neutral" or "arc-charcoal" => ColorThemeId.Neutral,
            "amber" or "solar-amber" or "solarambler" or "arc-amber" => ColorThemeId.Amber,
            _ => null
        };
    }

    public static InterfaceLanguageMode? ParseLanguage(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw))
        {
            return null;
        }

        return raw.Trim().ToLowerInvariant() switch
        {
            "en" or "en-us" or "english" => InterfaceLanguageMode.English,
            "zh" or "zh-hans" or "zh-cn" => InterfaceLanguageMode.SimplifiedChinese,
            "system" => InterfaceLanguageMode.System,
            _ => null
        };
    }
}
