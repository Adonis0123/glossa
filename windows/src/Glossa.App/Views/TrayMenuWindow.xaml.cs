using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Automation;
using System.Windows.Interop;
using Glossa.App.Interop;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.App.Views;

public sealed record TrayMenuState(
    TriggerKeys Triggers,
    bool HasClipboardImage,
    bool HasLastScreenshot,
    bool HasUpdateAvailable,
    bool IsOpeningImage = false);

public sealed record TrayMenuActions(
    Action TranslateText,
    Action CaptureAndTranslate,
    Action CaptureText,
    Action TranslateClipboardImage,
    Action SelectClipboardText,
    Action ReopenLastScreenshot,
    Action ForgetLastScreenshot,
    Action OpenSettings,
    Action OpenShortcutSettings,
    Action CheckForUpdates,
    Action OpenSetupGuide,
    Action Quit,
    Action? OpenImage = null);

public sealed record TrayMenuEntry(
    string Title,
    string Icon,
    Action? Command,
    string? Shortcut = null,
    string? DisabledReason = null,
    bool HasUpdate = false)
{
    public bool IsSeparator => Command is null;
    public bool Enabled => !IsSeparator && DisabledReason is null;
}

public partial class TrayMenuWindow : Window
{
    public event Action? Dismissed;

    public TrayMenuWindow() => InitializeComponent();

    public static IReadOnlyList<TrayMenuEntry> BuildItems(TrayMenuState state, TrayMenuActions actions)
    {
        var items = new List<TrayMenuEntry>();
        var divider = new TrayMenuEntry("", "", null);
        var clipboardHint = state.HasClipboardImage ? null : UIStrings.Menu.ClipboardHint;
        var captureHint = state.HasLastScreenshot ? null : UIStrings.Menu.CaptureHint;
        if (state.Triggers.IsEmpty)
        {
            items.Add(new(UIStrings.Menu.TriggerOff, "\uE765", actions.OpenShortcutSettings));
            items.Add(divider);
        }

        items.Add(new(UIStrings.Menu.TranslateText, "\uE70F", actions.TranslateText, state.Triggers.Input?.ToCanonicalString()));
        items.Add(new(UIStrings.Menu.TranslateImage, "\uE7A8", actions.CaptureAndTranslate, state.Triggers.Image?.ToCanonicalString()));
        items.Add(new(UIStrings.Menu.SelectImageText, "\uE8D2", actions.CaptureText, state.Triggers.SelectText?.ToCanonicalString()));
        if (actions.OpenImage is not null)
        {
            items.Add(new(
                state.IsOpeningImage ? UIStrings.Menu.OpeningImage : UIStrings.Menu.OpenImage,
                "\uEB9F",
                actions.OpenImage,
                DisabledReason: state.IsOpeningImage ? UIStrings.Menu.OpeningImage : null));
        }
        items.Add(divider);
        items.Add(new(UIStrings.Menu.TranslateClipboardImage, "\uE77F", actions.TranslateClipboardImage, DisabledReason: clipboardHint));
        items.Add(new(UIStrings.Menu.SelectClipboardText, "\uE8C8", actions.SelectClipboardText, DisabledReason: clipboardHint));
        items.Add(new(UIStrings.Menu.Reopen, "\uE81C", actions.ReopenLastScreenshot, state.Triggers.Reopen?.ToCanonicalString(), captureHint));
        items.Add(new(UIStrings.Menu.Forget, "\uE74D", actions.ForgetLastScreenshot, DisabledReason: captureHint));
        items.Add(divider);
        items.Add(new(UIStrings.Menu.Settings, "\uE713", actions.OpenSettings));
        items.Add(new(UIStrings.Menu.CheckForUpdates, "\uE895", actions.CheckForUpdates, HasUpdate: state.HasUpdateAvailable));
        items.Add(new(UIStrings.Menu.SetUp, "\uE897", actions.OpenSetupGuide));
        items.Add(divider);
        items.Add(new(UIStrings.Menu.Quit, "\uE7E8", actions.Quit));
        return items;
    }

    internal void Populate(TrayMenuState state, TrayMenuActions actions)
    {
        Commands.Items.Clear();
        foreach (var entry in BuildItems(state, actions))
        {
            if (entry.IsSeparator)
            {
                var separator = new Separator { Margin = new Thickness(10, 4, 10, 4), Height = 1 };
                separator.SetResourceReference(BackgroundProperty, "Brush.Border");
                Commands.Items.Add(separator);
                continue;
            }

            var help = entry.HasUpdate ? UIStrings.Menu.AvailableUpdate : entry.DisabledReason;
            var item = new MenuItem
            {
                Header = entry.Title,
                Icon = entry.Icon,
                InputGestureText = entry.Shortcut ?? string.Empty,
                Style = (Style)FindResource("TrayItem"),
                IsEnabled = entry.Enabled,
                Tag = entry.HasUpdate ? "update" : null,
                ToolTip = help
            };
            AutomationProperties.SetName(item, entry.Title);
            if (entry.Shortcut is not null) AutomationProperties.SetAcceleratorKey(item, entry.Shortcut);
            if (help is not null) AutomationProperties.SetHelpText(item, help);
            item.Click += (_, _) =>
            {
                Hide();
                entry.Command?.Invoke();
            };
            Commands.Items.Add(item);
        }

        MenuScroll.ScrollToTop();
        Surface.Measure(new Size(420, double.PositiveInfinity));
        Width = Math.Max(272, Math.Ceiling(Surface.DesiredSize.Width));
    }

    public void ShowAtCursor(Win32Interop.POINT point, TrayMenuState state, TrayMenuActions actions)
    {
        Populate(state, actions);
        var (area, scale) = MonitorWorkArea.Near(point);
        Width = Math.Min(Width, area.Width / scale);
        MaxHeight = area.Height / scale;
        Surface.Measure(new Size(Width, MaxHeight));
        var height = Math.Min(MaxHeight, Surface.DesiredSize.Height);
        var widthPx = (int)Math.Ceiling(Width * scale);
        var heightPx = (int)Math.Ceiling(height * scale);
        var x = Math.Clamp(point.X - widthPx / 2, area.Left, Math.Max(area.Left, area.Right - widthPx));
        var y = Math.Clamp(point.Y + heightPx > area.Bottom ? point.Y - heightPx : point.Y,
            area.Top, Math.Max(area.Top, area.Bottom - heightPx));

        // WHY: Window creation must use the target monitor's DPI before positioning in physical pixels.
        Left = x / scale;
        Top = y / scale;
        Show();
        Win32Interop.SetWindowPos(new WindowInteropHelper(this).Handle, 0, x, y, 0, 0,
            Win32Interop.SWP_NOSIZE | Win32Interop.SWP_NOZORDER | Win32Interop.SWP_NOACTIVATE);
        Activate();
    }

    private void OnWindowDeactivated(object? sender, EventArgs e)
    {
        if (IsVisible && Application.Current is not App { IsPreviewMode: true }) Hide();
    }

    private void OnWindowPreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            e.Handled = true;
            if (Application.Current is App { IsPreviewMode: true }) Close();
            else Hide();
            Dismissed?.Invoke();
            return;
        }

        if (e.Key is not (Key.Up or Key.Down or Key.Home or Key.End)) return;
        var items = Commands.Items.OfType<MenuItem>().Where(item => item.IsEnabled).ToArray();
        if (items.Length == 0) return;
        var index = Array.FindIndex(items, item => item.IsKeyboardFocusWithin);
        var next = e.Key switch
        {
            Key.Home => 0,
            Key.End => items.Length - 1,
            Key.Up => (index <= 0 ? items.Length : index) - 1,
            _ => (index + 1) % items.Length
        };
        items[next].Focus();
        items[next].BringIntoView();
        e.Handled = true;
    }
}
