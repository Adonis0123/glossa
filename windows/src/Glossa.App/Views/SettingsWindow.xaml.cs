using System.ComponentModel;
using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using Glossa.App.Interop;
using Glossa.App.Theming;
using Glossa.App.ViewModels;
using Glossa.Core;

namespace Glossa.App.Views;

public partial class SettingsWindow : Window
{
    private readonly SettingsViewModel _vm;

    public SettingsViewModel ViewModel => _vm;

    public SettingsWindow(SettingsViewModel viewModel)
    {
        InitializeComponent();
        _vm = viewModel;
        DataContext = _vm;

        SourceInitialized += (_, _) =>
        {
            MonitorWorkArea.FitCenteredWindow(this);
            ThemeManager.Shared.ApplyWindowChrome(this);
        };
        Deactivated += (_, _) => _vm.CancelShortcutRecording();
        Closed += (_, _) => _vm.Detach();
    }

    private void OnWindowPreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (_vm.RecordingSlotId is not null)
        {
            // WHY: Recording Alt+F4 would stop it from closing windows in every app.
            if (e.Key == Key.System && e.SystemKey == Key.F4 && Keyboard.Modifiers == ModifierKeys.Alt) return;
            e.Handled = true;
            _vm.RecordKeyPress(e.Key == Key.System ? e.SystemKey : e.Key, Keyboard.Modifiers);
        }
    }

    private void OnThemePickerPreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Left)
        {
            e.Handled = true;
            _vm.CycleThemeByKeyboard(-1);
        }
        else if (e.Key == Key.Right)
        {
            e.Handled = true;
            _vm.CycleThemeByKeyboard(1);
        }
        else if (e.Key == Key.Up)
        {
            e.Handled = true;
            _vm.CycleThemeByKeyboard(-2);
        }
        else if (e.Key == Key.Down)
        {
            e.Handled = true;
            _vm.CycleThemeByKeyboard(2);
        }
    }

    private void OnNavGeneralClick(object sender, RoutedEventArgs e) => _vm.ActiveSection = SettingsSection.General;
    private void OnNavShortcutsClick(object sender, RoutedEventArgs e) => _vm.ActiveSection = SettingsSection.Shortcuts;
    private void OnNavScreenshotsClick(object sender, RoutedEventArgs e) => _vm.ActiveSection = SettingsSection.Screenshots;
    private void OnNavEnginesClick(object sender, RoutedEventArgs e) => _vm.ActiveSection = SettingsSection.Engines;
    private void OnNavPrivacyClick(object sender, RoutedEventArgs e) => _vm.ActiveSection = SettingsSection.Privacy;
    private void OnNavReadAloudClick(object sender, RoutedEventArgs e) => _vm.ActiveSection = SettingsSection.ReadAloud;
    private void OnNavUpdatesClick(object sender, RoutedEventArgs e) => _vm.ActiveSection = SettingsSection.Updates;

    private void OnGreenThemeClick(object sender, RoutedEventArgs e) => _vm.SelectedTheme = ColorThemeId.Green;
    private void OnBlueThemeClick(object sender, RoutedEventArgs e) => _vm.SelectedTheme = ColorThemeId.Blue;
    private void OnNeutralThemeClick(object sender, RoutedEventArgs e) => _vm.SelectedTheme = ColorThemeId.Neutral;
    private void OnAmberThemeClick(object sender, RoutedEventArgs e) => _vm.SelectedTheme = ColorThemeId.Amber;

    private void OnRecordShortcutSlotClick(object sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: string slotId })
        {
            _vm.StartRecordingShortcut(slotId);
        }
    }

    private void OnClearShortcutSlotClick(object sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: string slotId })
        {
            _vm.ClearShortcutSlot(slotId);
        }
    }

    private void OnClearOrUndoAllShortcutsClick(object sender, RoutedEventArgs e) => _vm.ToggleClearOrUndoAllShortcuts();
    private void OnRestoreDefaultShortcutsClick(object sender, RoutedEventArgs e) => _vm.RestoreDefaultShortcuts();

    private void OnMakeSelectedEngineDefaultClick(object sender, RoutedEventArgs e) => _vm.MakeSelectedConfigEngineDefault();
    private async void OnToggleChatGptSignInClick(object sender, RoutedEventArgs e)
    {
        await _vm.ToggleChatGptSignInAsync();
    }
    private void OnGetKeyClick(object sender, RoutedEventArgs e)
    {
        if (_vm.KeyPageUrl is not { } url) return;

        if (Application.Current is App { IsPreviewMode: false })
        {
            try
            {
                using var browser = Process.Start(new ProcessStartInfo(url) { UseShellExecute = true });
                _vm.ShowKeyPageAddress = false;
                return;
            }
            catch (Win32Exception)
            {
                // WHY: Without an HTTPS handler, users need the URL and may still have a key on the clipboard.
            }
        }

        _vm.ShowKeyPageAddress = true;
        KeyPageAddress.Focus();
        KeyPageAddress.SelectAll();
    }

    private void OnSaveEngineSecretClick(object sender, RoutedEventArgs e) => _vm.SaveSecretForSelectedEngine();
    private void OnRemoveEngineSecretClick(object sender, RoutedEventArgs e) => _vm.RemoveSecretForSelectedEngine();

    private async void OnRunTestTranslationClick(object sender, RoutedEventArgs e)
    {
        await _vm.RunOrCancelTestTranslationAsync();
    }


    private async void OnCheckForUpdatesClick(object sender, RoutedEventArgs e)
    {
        await _vm.Updates.RunActionAsync();
    }

    private void OnOpenGitHubReleasesClick(object sender, RoutedEventArgs e) => _vm.Updates.OpenReleases();
    private void OnManageOfflineClick(object sender, RoutedEventArgs e)
    {
        _vm.ActiveSection = SettingsSection.Engines;
        _vm.SelectedEngineForConfig = EngineKind.OnDevice;
    }

    private void OnOpenSetupGuideClick(object sender, RoutedEventArgs e) => _vm.RequestOpenOnboarding();
}
