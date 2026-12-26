using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace BeepBar.App;

/// <summary>The privacy notice over the first run or the settings.</summary>
internal static class PrivacyNoticeDialog
{
    /// <summary>For a check, which waits until the dialog is open.</summary>
    internal static Action<ContentDialog>? Opened { get; set; }

    /// <param name="owner">The page it opens over.</param>
    /// <param name="text">The texts of the app: the notice is in their language.</param>
    public static async void Show(FrameworkElement owner, Func<string, string> text)
    {
        var words = new TextBlock
        {
            Text = PrivacyNotice.Read(text("LanguageTag")) ?? text("privacy_notice_unavailable_contact_tommaso_vacca_49391e"),
            TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true,
        };
        AutomationProperties.SetAutomationId(words, "privacy.text");
        var dialog = new ContentDialog
        {
            XamlRoot = owner.XamlRoot, RequestedTheme = owner.ActualTheme, Title = text("privacy_notice_5c4e33"),
            Content = new ScrollViewer { Content = words, Padding = new Thickness(0, 0, 16, 0) }, // room for the scroll bar
            CloseButtonText = text("close_c35e5c"), DefaultButton = ContentDialogButton.Close,
        };
        dialog.Opened += (_, _) => Opened?.Invoke(dialog);
        try { await dialog.ShowAsync(); }
        catch (System.Runtime.InteropServices.COMException error) { System.Diagnostics.Debug.WriteLine(error); } // another dialog is open
    }
}
