using System.Windows;

namespace Glossa.App.Theming;

public static class UiProps
{
    public static readonly DependencyProperty IsSelectedProperty = DependencyProperty.RegisterAttached(
        "IsSelected",
        typeof(bool),
        typeof(UiProps),
        new FrameworkPropertyMetadata(false));

    public static bool GetIsSelected(DependencyObject element)
        => (bool)element.GetValue(IsSelectedProperty);

    public static void SetIsSelected(DependencyObject element, bool value)
        => element.SetValue(IsSelectedProperty, value);
}
