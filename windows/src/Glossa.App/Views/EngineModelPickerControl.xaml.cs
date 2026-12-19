using System.Windows;
using System.Windows.Controls;
using Glossa.App.ViewModels;

namespace Glossa.App.Views;

public partial class EngineModelPickerControl : UserControl
{
    public EngineModelPickerControl()
    {
        InitializeComponent();
    }

    private async void OnRefreshModelsClick(object sender, RoutedEventArgs e)
    {
        if (DataContext is EngineModelPickerViewModel vm)
        {
            await vm.RefreshModelsAsync();
        }
    }
}
