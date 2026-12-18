using System.Windows;
using System.Windows.Controls;
using Glossa.App.Theming;
using Glossa.Core.Generated;

namespace Glossa.App.Views;

public enum RetranslateConfirmationChoice
{
    Cancel,
    KeepEditsAndRetranslateRest,
    ReplaceAndRetranslate
}

public static class RetranslateConfirmDialog
{
    public static RetranslateConfirmationChoice Show(
        Window? owner,
        bool canKeepEdits,
        Action<Window?>? onDialogLifecycle = null)
    {
        var choice = RetranslateConfirmationChoice.Cancel;
        var dialog = new Window
        {
            Title = UIStrings.AppName,
            Owner = owner,
            WindowStartupLocation = owner is not null ? WindowStartupLocation.CenterOwner : WindowStartupLocation.CenterScreen,
            SizeToContent = SizeToContent.Height,
            Width = 420,
            ResizeMode = ResizeMode.NoResize,
            ShowInTaskbar = false
        };
        dialog.SetResourceReference(Window.BackgroundProperty, "Brush.Popover");
        dialog.SetResourceReference(Window.ForegroundProperty, "Brush.Foreground");
        dialog.SetResourceReference(Window.FontFamilyProperty, "Font.Sans");
        dialog.SourceInitialized += (_, _) => ThemeManager.Shared.ApplyWindowChrome(dialog);

        var root = new StackPanel { Margin = new Thickness(20, 18, 20, 18) };

        var title = new TextBlock
        {
            Text = UIStrings.Text("Replace your edited translation?", "要覆盖手动修改的译文吗？"),
            FontSize = 15,
            FontWeight = FontWeights.SemiBold,
            TextWrapping = TextWrapping.Wrap
        };
        root.Children.Add(title);

        var detail = new TextBlock
        {
            Text = canKeepEdits
                ? UIStrings.Text(
                    "Some paragraphs have manual edits. You can keep them and retranslate only the rest.",
                    "部分段落包含手动修改的译文。你可以保留这些修改，只重译其他段落。")
                : UIStrings.Text(
                    "Retranslating will replace your manual edits with a fresh translation.",
                    "重新翻译会用新译文替换你手动修改的内容。"),
            FontSize = 13,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 8, 0, 16)
        };
        detail.SetResourceReference(TextBlock.ForegroundProperty, "Brush.MutedForeground");
        root.Children.Add(detail);

        var actions = new StackPanel();

        if (canKeepEdits)
        {
            var keepBtn = new Button
            {
                Content = UIStrings.Text("Keep My Edits and Retranslate the Rest", "保留手动修改，只重译其他段落"),
                HorizontalContentAlignment = HorizontalAlignment.Center,
                IsDefault = true,
                Margin = new Thickness(0, 0, 0, 8)
            };
            keepBtn.SetResourceReference(FrameworkElement.StyleProperty, "PrimaryButtonStyle");
            keepBtn.Click += (_, _) =>
            {
                choice = RetranslateConfirmationChoice.KeepEditsAndRetranslateRest;
                dialog.DialogResult = true;
            };
            actions.Children.Add(keepBtn);
        }

        var replaceBtn = new Button
        {
            Content = UIStrings.Text("Replace and Retranslate", "覆盖并重新翻译"),
            HorizontalContentAlignment = HorizontalAlignment.Center,
            Margin = new Thickness(0, 0, 0, 8)
        };
        replaceBtn.SetResourceReference(FrameworkElement.StyleProperty, "SecondaryButtonStyle");
        replaceBtn.SetResourceReference(Control.ForegroundProperty, "Brush.DangerText");
        replaceBtn.SetResourceReference(Control.BorderBrushProperty, "Brush.DangerBorder");
        replaceBtn.Click += (_, _) =>
        {
            choice = RetranslateConfirmationChoice.ReplaceAndRetranslate;
            dialog.DialogResult = true;
        };
        actions.Children.Add(replaceBtn);

        var cancelBtn = new Button
        {
            Content = UIStrings.Popover.Cancel,
            HorizontalContentAlignment = HorizontalAlignment.Center,
            IsCancel = true
        };
        cancelBtn.SetResourceReference(FrameworkElement.StyleProperty, "SecondaryButtonStyle");
        cancelBtn.Click += (_, _) =>
        {
            choice = RetranslateConfirmationChoice.Cancel;
            dialog.DialogResult = false;
        };
        actions.Children.Add(cancelBtn);

        root.Children.Add(actions);
        dialog.Content = root;
        onDialogLifecycle?.Invoke(dialog);
        try
        {
            dialog.ShowDialog();
        }
        finally
        {
            onDialogLifecycle?.Invoke(null);
        }
        return choice;
    }
}
