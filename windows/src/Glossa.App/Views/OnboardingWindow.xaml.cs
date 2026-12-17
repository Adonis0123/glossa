using System.Windows;
using Glossa.App.Interop;
using Glossa.App.Theming;
using Glossa.App.ViewModels;

namespace Glossa.App.Views;

public partial class OnboardingWindow : Window
{
    private readonly OnboardingViewModel _vm;

    public OnboardingViewModel ViewModel => _vm;

    public OnboardingWindow(OnboardingViewModel viewModel)
    {
        InitializeComponent();
        _vm = viewModel;
        DataContext = _vm;

        SourceInitialized += (_, _) =>
        {
            MonitorWorkArea.FitCenteredWindow(this);
            ThemeManager.Shared.ApplyWindowChrome(this);
        };
        Closed += (_, _) => _vm.Detach();
    }

    private void OnCopyBookingCodeClick(object sender, RoutedEventArgs e) => _vm.CopyPracticeBookingCode();

    private void OnTryPracticeTicketClick(object sender, RoutedEventArgs e) => _vm.OpenPracticeTicketWorkspace();

    private async void OnTryOfflineClick(object sender, RoutedEventArgs e) => await _vm.TryOfflineAsync();

    private void OnOpenEngineSettingsClick(object sender, RoutedEventArgs e) => _vm.OpenEngineSettings();

    private void OnOpenTranslateTextClick(object sender, RoutedEventArgs e) => _vm.OpenTranslateText();

    private void OnDoneClick(object sender, RoutedEventArgs e)
    {
        Close();
    }
}
