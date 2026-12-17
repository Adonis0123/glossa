using System.ComponentModel;
using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using Glossa.App.ViewModels;

namespace Glossa.App.Views;

public partial class OfflinePackPanel : UserControl
{
    private const string RuntimeSupport = "https://learn.microsoft.com/en-us/cpp/windows/latest-supported-vc-redist?view=msvc-170";

    public OfflinePackPanel() => InitializeComponent();

    private async void OnDownloadClick(object sender, RoutedEventArgs e)
    {
        if (DataContext is OfflineSetupViewModel model) await model.DownloadAsync();
    }

    private void OnCancelClick(object sender, RoutedEventArgs e)
    {
        if (DataContext is OfflineSetupViewModel model) model.Cancel();
    }

    private void OnRuntimeHelpClick(object sender, RoutedEventArgs e)
    {
        if (Application.Current is not App { IsPreviewMode: false }) return;
        try
        {
            Process.Start(new ProcessStartInfo(RuntimeSupport) { UseShellExecute = true });
        }
        catch (Win32Exception)
        {
            if (sender is Button button) button.ToolTip = RuntimeSupport;
        }
    }
}
