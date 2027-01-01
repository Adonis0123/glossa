using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Glossa.App.Theming;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.App.Preview;

public sealed record BatchSnapshotJob(
    string Scene,
    string OutputPath,
    string? Theme = ThemeTokens.DefaultPaletteId,
    bool Dark = false,
    string? Lang = "en",
    double Dpi = 144.0,
    bool HighContrast = false);

public static class SnapshotRenderer
{
    private static readonly JsonSerializerOptions BatchJsonOptions = new()
    {
        PropertyNameCaseInsensitive = true
    };

    public static void RenderBatchFromManifest(string manifestJsonPath)
    {
        var json = File.ReadAllText(manifestJsonPath);
        var jobs = JsonSerializer.Deserialize<List<BatchSnapshotJob>>(json, BatchJsonOptions) ?? [];
        foreach (var job in jobs)
        {
            var theme = CliOptions.ParseTheme(job.Theme) ?? ColorThemeId.Amber;
            var lang = CliOptions.ParseLanguage(job.Lang) ?? InterfaceLanguageMode.English;
            UIStrings.IsChinese = lang == InterfaceLanguageMode.SimplifiedChinese;
            ThemeManager.Shared.Initialize(
                initialTheme: theme,
                appearance: job.Dark ? AppearancePreference.Dark : AppearancePreference.Light,
                highContrastOverride: job.HighContrast,
                targetResources: Application.Current?.Resources,
                hookSystemEvents: false);

            RenderSceneToPng(job.Scene, job.OutputPath, job.Dpi > 0 ? job.Dpi : 144.0);
        }
    }

    public static void RenderSceneToPng(string scene, string outputPngPath, double dpi = 144.0)
    {
        var window = PreviewSceneFactory.CreateSceneWindow(scene);
        try
        {
            RenderWindowContentToPng(window, outputPngPath, dpi);
        }
        finally
        {
            window.Close();
        }
    }

    public static void RenderWindowContentToPng(Window window, string outputPngPath, double dpi = 144.0)
    {
        if (window.Content is not FrameworkElement content)
        {
            throw new InvalidOperationException("Preview window has no FrameworkElement content to render.");
        }

        // WHY: Detaching the root drops inherited bindings and resources, including the bound title.
        var dataContext = window.DataContext;
        var winResources = window.Resources;
        var isFrameless = window.WindowStyle == WindowStyle.None;
        var autoWidth = window.SizeToContent is SizeToContent.Width or SizeToContent.WidthAndHeight;
        var targetWidth = !autoWidth && !double.IsNaN(window.Width) && window.Width > 0
            ? window.Width
            : (autoWidth ? double.PositiveInfinity : 680.0);
        var autoHeight = window.SizeToContent is SizeToContent.Height or SizeToContent.WidthAndHeight;
        var targetHeight = !autoHeight && !double.IsNaN(window.Height) && window.Height > 0
            ? window.Height
            : double.PositiveInfinity;

        FlushDispatcher();
        var resolvedTitle = !string.IsNullOrWhiteSpace(window.Title) ? window.Title : "Keyling";

        window.Content = null;

        foreach (var key in winResources.Keys)
        {
            if (!content.Resources.Contains(key))
            {
                content.Resources[key] = winResources[key];
            }
        }

        content.DataContext = dataContext;

        FrameworkElement rootElement = isFrameless
            ? content
            : WrapWithThemedWindowFrame(resolvedTitle, content, window.Background);

        rootElement.DataContext = dataContext;

        if (Application.Current?.Resources is { } appResources)
        {
            foreach (var key in appResources.Keys)
            {
                if (!rootElement.Resources.Contains(key))
                {
                    rootElement.Resources[key] = appResources[key];
                }
            }
        }

        foreach (var key in winResources.Keys)
        {
            if (!rootElement.Resources.Contains(key))
            {
                rootElement.Resources[key] = winResources[key];
            }
        }

        // WHY: Measuring the entire root includes the transparent margin needed by the shadow.
        var host = new Grid
        {
            Background = Brushes.Transparent
        };
        if (!double.IsInfinity(targetWidth))
        {
            host.Width = targetWidth;
        }
        if (!double.IsInfinity(targetHeight))
        {
            // WHY: WPF Window.Height already includes the non-client area.
            host.Height = targetHeight;
        }

        host.Children.Add(rootElement);

        var measureSize = new Size(
            double.IsInfinity(targetWidth) ? 2400 : targetWidth,
            double.IsInfinity(targetHeight) ? 2400 : host.Height);

        host.Measure(measureSize);
        FlushDispatcher();
        host.Measure(measureSize);

        var finalWidth = double.IsInfinity(targetWidth)
            ? Math.Max(32, Math.Ceiling(host.DesiredSize.Width))
            : Math.Max(200, targetWidth);
        var finalHeight = double.IsInfinity(targetHeight)
            ? Math.Max(autoWidth ? 24 : 140, Math.Ceiling(host.DesiredSize.Height))
            : host.Height;

        host.Arrange(new Rect(0, 0, finalWidth, finalHeight));
        host.UpdateLayout();
        FlushDispatcher();
        host.Measure(new Size(
            double.IsInfinity(targetWidth) ? 2400 : finalWidth,
            double.IsInfinity(targetHeight) ? 2400 : finalHeight));
        if (double.IsInfinity(targetWidth))
        {
            finalWidth = Math.Max(32, Math.Ceiling(host.DesiredSize.Width));
        }
        if (double.IsInfinity(targetHeight))
        {
            finalHeight = Math.Max(autoWidth ? 24 : 140, Math.Ceiling(host.DesiredSize.Height));
        }

        host.Arrange(new Rect(0, 0, finalWidth, finalHeight));
        host.UpdateLayout();

        var scale = dpi / 96.0;
        var pxWidth = Math.Max(1, (int)Math.Ceiling(finalWidth * scale));
        var pxHeight = Math.Max(1, (int)Math.Ceiling(finalHeight * scale));

        var rtb = new RenderTargetBitmap(pxWidth, pxHeight, dpi, dpi, PixelFormats.Pbgra32);
        rtb.Render(host);
        rtb.Freeze();

        var dir = Path.GetDirectoryName(Path.GetFullPath(outputPngPath));
        if (!string.IsNullOrWhiteSpace(dir))
        {
            Directory.CreateDirectory(dir);
        }

        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(rtb));
        var tempFile = outputPngPath + ".tmp";
        using (var fs = new FileStream(tempFile, FileMode.Create, FileAccess.Write, FileShare.None))
        {
            encoder.Save(fs);
        }

        File.Move(tempFile, outputPngPath, overwrite: true);
    }

    private static void FlushDispatcher()
    {
        Dispatcher.CurrentDispatcher.Invoke(static () => { }, DispatcherPriority.ContextIdle);
    }

    private static Border WrapWithThemedWindowFrame(string title, FrameworkElement body, Brush? windowBg)
    {
        var variants = ThemeManager.Shared.CurrentVariants;
        var cardBg = new SolidColorBrush(ThemeManager.ToMediaColor(variants.Card));
        var winBg = windowBg ?? new SolidColorBrush(ThemeManager.ToMediaColor(variants.WindowBackground));
        var borderBrush = new SolidColorBrush(ThemeManager.ToMediaColor(variants.Border));
        var fgBrush = new SolidColorBrush(ThemeManager.ToMediaColor(variants.Foreground));
        var mutedBrush = new SolidColorBrush(ThemeManager.ToMediaColor(variants.MutedForeground));

        var titleBar = new Border
        {
            Height = 36,
            Background = cardBg,
            BorderBrush = borderBrush,
            BorderThickness = new Thickness(0, 0, 0, 1),
            CornerRadius = new CornerRadius(10, 10, 0, 0),
            Padding = new Thickness(14, 0, 14, 0)
        };

        var titleDock = new DockPanel();
        var windowButtons = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            VerticalAlignment = VerticalAlignment.Center
        };
        DockPanel.SetDock(windowButtons, Dock.Right);
        windowButtons.Children.Add(new TextBlock { Text = "─", FontSize = 11, Foreground = mutedBrush, Margin = new Thickness(0, 0, 14, 0) });
        windowButtons.Children.Add(new TextBlock { Text = "□", FontSize = 11, Foreground = mutedBrush, Margin = new Thickness(0, 0, 14, 0) });
        windowButtons.Children.Add(new TextBlock { Text = "✕", FontSize = 11, Foreground = mutedBrush });
        titleDock.Children.Add(windowButtons);

        titleDock.Children.Add(new TextBlock
        {
            Text = title,
            FontSize = 12.5,
            FontWeight = FontWeights.Medium,
            Foreground = fgBrush,
            VerticalAlignment = VerticalAlignment.Center
        });
        titleBar.Child = titleDock;

        var grid = new Grid();
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        Grid.SetRow(titleBar, 0);
        Grid.SetRow(body, 1);
        grid.Children.Add(titleBar);
        grid.Children.Add(body);

        return new Border
        {
            Background = winBg,
            BorderBrush = borderBrush,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(10),
            ClipToBounds = true,
            Child = grid
        };
    }
}
