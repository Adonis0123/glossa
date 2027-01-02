using System.ComponentModel;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using Glossa.App.Interop;
using Glossa.Core;
using Glossa.Core.Generated;
using Microsoft.Win32;

namespace Glossa.App.Theming;

public sealed class ThemeManager : IDisposable
{
    public static ThemeManager Shared { get; } = new();

    private ColorThemeId _theme = ColorThemeId.Amber;
    private AppearancePreference _appearance = AppearancePreference.System;
    private bool? _highContrastOverride;
    private bool _systemHooked;

    public event EventHandler? ThemeChanged;

    public ColorThemeId CurrentTheme => _theme;
    public AppearancePreference Appearance => _appearance;

    public bool IsHighContrast => _highContrastOverride ?? SystemParameters.HighContrast;

    public bool IsDark => _appearance switch
    {
        AppearancePreference.Dark => true,
        AppearancePreference.Light => false,
        _ => IsHighContrast ? IsSystemHighContrastDark() : !IsWindowsLightThemeEnabled()
    };

    public ThemePaletteData CurrentPaletteData => GetPaletteData(_theme);

    public ThemePaletteVariants CurrentVariants => CurrentPaletteData.Resolve(IsDark, IsHighContrast);

    public static ThemePaletteData GetPaletteData(ColorThemeId id) => id switch
    {
        ColorThemeId.Blue => ThemeTokens.Blue,
        ColorThemeId.Green => ThemeTokens.Green,
        ColorThemeId.Neutral => ThemeTokens.Neutral,
        _ => ThemeTokens.Amber
    };

    public void Initialize(
        ColorThemeId initialTheme = ColorThemeId.Amber,
        AppearancePreference appearance = AppearancePreference.System,
        bool? highContrastOverride = null,
        ResourceDictionary? targetResources = null,
        bool hookSystemEvents = true)
    {
        _theme = initialTheme;
        _appearance = appearance;
        _highContrastOverride = highContrastOverride;

        if (hookSystemEvents && !_systemHooked)
        {
            _systemHooked = true;
            SystemParameters.StaticPropertyChanged += OnSystemParametersChanged;
            SystemEvents.UserPreferenceChanged += OnUserPreferenceChanged;
        }

        ApplyToResources(targetResources ?? Application.Current?.Resources);
    }

    public void SetTheme(ColorThemeId theme, ResourceDictionary? targetResources = null)
    {
        if (_theme == theme && targetResources is null)
        {
            ApplyToResources(Application.Current?.Resources);
            return;
        }

        _theme = theme;
        var appResources = Application.Current?.Resources;
        var updatesAppTheme = targetResources is null || ReferenceEquals(targetResources, appResources);
        ApplyToResources(targetResources ?? appResources);
        if (updatesAppTheme)
        {
            NotifyAppThemeChanged();
        }
    }

    public void SetAppearance(AppearancePreference appearance, bool? highContrastOverride = null, ResourceDictionary? targetResources = null)
    {
        _appearance = appearance;
        if (highContrastOverride.HasValue)
        {
            _highContrastOverride = highContrastOverride;
        }

        var appResources = Application.Current?.Resources;
        var updatesAppTheme = targetResources is null || ReferenceEquals(targetResources, appResources);
        ApplyToResources(targetResources ?? appResources);
        if (updatesAppTheme)
        {
            NotifyAppThemeChanged();
        }
    }

    public void ApplyToResources(ResourceDictionary? resources)
    {
        if (resources is null)
        {
            return;
        }

        var v = CurrentVariants;
        SetBrush(resources, "Brush.WindowBackground", v.WindowBackground);
        SetBrush(resources, "Brush.Card", v.Card);
        SetBrush(resources, "Brush.Popover", v.Popover);
        SetBrush(resources, "Brush.Border", v.Border);
        SetBrush(resources, "Brush.Foreground", v.Foreground);
        SetBrush(resources, "Brush.Muted", v.Muted);
        SetBrush(resources, "Brush.MutedForeground", v.MutedForeground);
        SetBrush(resources, "Brush.SubtleForeground", v.SubtleForeground);
        SetBrush(resources, "Brush.Hover", v.Hover);
        SetBrush(resources, "Brush.Input", v.Input);
        SetBrush(resources, "Brush.Primary", v.Primary);
        SetBrush(resources, "Brush.PrimaryHover", v.PrimaryHover);
        SetBrush(resources, "Brush.PrimaryActive", v.PrimaryActive);
        SetBrush(resources, "Brush.PrimaryForeground", v.PrimaryForeground);
        SetBrush(resources, "Brush.Control", v.Control);
        SetBrush(resources, "Brush.Selected", v.Selected);
        SetBrush(resources, "Brush.Accent", v.Accent);
        SetBrush(resources, "Brush.AccentForeground", v.AccentForeground);
        SetBrush(resources, "Brush.Ring", v.Ring);
        SetBrush(resources, "Brush.RingHalo", v.RingHalo);
        SetBrush(resources, "Brush.Link", v.Link);
        SetBrush(resources, "Brush.TintBorder", v.TintBorder);

        SetBrush(resources, "Brush.Success", v.Success);
        SetBrush(resources, "Brush.SuccessText", v.SuccessText);
        SetBrush(resources, "Brush.SuccessSoft", v.SuccessSoft);
        SetBrush(resources, "Brush.WarningText", v.WarningText);
        SetBrush(resources, "Brush.WarningSoft", v.WarningSoft);
        SetBrush(resources, "Brush.DangerText", v.DangerText);
        SetBrush(resources, "Brush.DangerSoft", v.DangerSoft);
        SetBrush(resources, "Brush.DangerBorder", v.DangerBorder);
        SetBrush(resources, "Brush.ShadowTint", v.ShadowTint);
    }

    public void ApplyWindowChrome(Window window)
    {
        // WHY: A DWM frame would outline the rectangle behind WPF's own rounded corners.
        if (window.WindowStyle == WindowStyle.None) return;

        var hwnd = new WindowInteropHelper(window).Handle;
        if (hwnd != 0)
        {
            Win32Interop.ApplyDwmWindowChrome(hwnd, IsDark, CurrentVariants.Border);
        }
    }

    public static Color ToMediaColor(uint rgb, byte alpha = 0xFF)
    {
        var (r, g, b) = ThemeColorToken.ToRgb(rgb);
        return Color.FromArgb(alpha, r, g, b);
    }

    private static void SetBrush(ResourceDictionary resources, string key, uint rgb)
    {
        var color = ToMediaColor(rgb);
        if (resources.Contains(key) && resources[key] is SolidColorBrush existing && !existing.IsFrozen)
        {
            if (existing.Color != color)
            {
                existing.Color = color;
            }
        }
        else
        {
            resources[key] = new SolidColorBrush(color);
        }

        resources[key.Replace("Brush.", "Color.", StringComparison.Ordinal)] = color;
    }

    private void NotifyAppThemeChanged()
    {
        var app = Application.Current;
        if (app is null)
        {
            ThemeChanged?.Invoke(this, EventArgs.Empty);
            return;
        }

        var dispatcher = app.Dispatcher;
        if (dispatcher.HasShutdownStarted || dispatcher.HasShutdownFinished)
        {
            return;
        }

        if (!dispatcher.CheckAccess())
        {
            // WHY: Both Application.Windows and ThemeChanged UI subscribers are thread-affine to the Application dispatcher.
            _ = dispatcher.InvokeAsync(NotifyAppThemeChanged);
            return;
        }

        RefreshOpenWindowChrome();
        ThemeChanged?.Invoke(this, EventArgs.Empty);
    }

    private void RefreshOpenWindowChrome()
    {
        var app = Application.Current;
        if (app is null)
        {
            return;
        }

        var dispatcher = app.Dispatcher;
        if (dispatcher.HasShutdownStarted || dispatcher.HasShutdownFinished)
        {
            return;
        }

        if (!dispatcher.CheckAccess())
        {
            // WHY: Application.Windows is thread-affine to the Application dispatcher.
            _ = dispatcher.InvokeAsync(RefreshOpenWindowChrome);
            return;
        }

        foreach (Window window in app.Windows)
        {
            ApplyWindowChrome(window);
        }
    }

    private void OnSystemParametersChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (string.Equals(e.PropertyName, nameof(SystemParameters.HighContrast), StringComparison.Ordinal))
        {
            Application.Current?.Dispatcher.InvokeAsync(() =>
            {
                ApplyToResources(Application.Current?.Resources);
                RefreshOpenWindowChrome();
                ThemeChanged?.Invoke(this, EventArgs.Empty);
            });
        }
    }

    private void OnUserPreferenceChanged(object sender, UserPreferenceChangedEventArgs e)
    {
        if (e.Category is UserPreferenceCategory.General or UserPreferenceCategory.Color or UserPreferenceCategory.VisualStyle)
        {
            Application.Current?.Dispatcher.InvokeAsync(() =>
            {
                ApplyToResources(Application.Current?.Resources);
                RefreshOpenWindowChrome();
                ThemeChanged?.Invoke(this, EventArgs.Empty);
            });
        }
    }

    private static bool IsWindowsLightThemeEnabled()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            if (key?.GetValue("AppsUseLightTheme") is int value)
            {
                return value != 0;
            }
        }
        catch
        {
        }

        return true;
    }

    private static bool IsSystemHighContrastDark()
    {
        var bg = SystemColors.WindowColor;
        var luminance = (0.2126 * bg.R) + (0.7152 * bg.G) + (0.0722 * bg.B);
        return luminance < 128.0;
    }

    public void Dispose()
    {
        if (_systemHooked)
        {
            _systemHooked = false;
            SystemParameters.StaticPropertyChanged -= OnSystemParametersChanged;
            SystemEvents.UserPreferenceChanged -= OnUserPreferenceChanged;
        }
    }
}
