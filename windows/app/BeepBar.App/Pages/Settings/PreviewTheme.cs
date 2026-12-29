#if DEBUG
using System.Security;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.Win32;
using Windows.UI.ViewManagement;

namespace BeepBar.App;

internal sealed partial class HomePreview
{
    private const string PreviewThemePreference = "Theme";
    private ElementTheme previewTheme;
    private bool persistPreviewTheme;
    private Grid? previewTint;
    private Grid? previewRoot;

    private ResourceDictionary ActivePreviewPalette => (ResourceDictionary)previewPalettes.ThemeDictionaries[
        navigation.RequestedTheme == ElementTheme.Dark ? "Dark" : "Light"];

    private SolidColorBrush Brush(string key)
    {
        if (!previewBrushes.TryGetValue(key, out var brush))
        {
            // Keep the brush references assigned to existing controls and recolor them in place.
            var source = (SolidColorBrush)ActivePreviewPalette[key];
            previewBrushes[key] = brush = new SolidColorBrush(source.Color) { Opacity = source.Opacity };
        }
        return brush;
    }

    private static ElementTheme SavedPreviewTheme()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(PreviewRegistryKey);
            return key?.GetValue(PreviewThemePreference) is string value && Enum.TryParse<ElementTheme>(value, out var theme)
                && Enum.IsDefined(theme) ? theme : ElementTheme.Default;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or SecurityException)
        {
            return ElementTheme.Default;
        }
    }

    private void SelectPreviewTheme(ElementTheme theme)
    {
        previewTheme = theme;
        if (persistPreviewTheme)
        {
            try
            {
                using var key = Registry.CurrentUser.CreateSubKey(PreviewRegistryKey);
                key.SetValue(PreviewThemePreference, theme.ToString());
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or SecurityException)
            {
                // Changing the current window still works if the preference cannot be written.
            }
        }
        ApplyPreviewTheme();
    }

    private void WatchSystemTheme(Window window, Grid root)
    {
        previewRoot = root;
        var settings = new UISettings();
        settings.ColorValuesChanged += ColorValuesChanged;
        window.Closed += (_, _) => settings.ColorValuesChanged -= ColorValuesChanged;

        void ColorValuesChanged(UISettings _, object args)
        {
            window.DispatcherQueue.TryEnqueue(() =>
            {
                if (previewTheme == ElementTheme.Default) ApplyPreviewTheme();
            });
        }
    }

    private void ApplyPreviewTheme()
    {
        var theme = previewTheme;
        if (theme == ElementTheme.Default)
        {
            var background = new UISettings().GetColorValue(UIColorType.Background);
            theme = background.R + background.G + background.B < 3 * 128 ? ElementTheme.Dark : ElementTheme.Light;
        }
        if (navigation.RequestedTheme == theme) return;

        navigation.RequestedTheme = theme;
        if (previewRoot is not null) previewRoot.RequestedTheme = theme;
        var palette = ActivePreviewPalette;
        foreach (var (key, brush) in previewBrushes)
        {
            var source = (SolidColorBrush)palette[key];
            brush.Color = source.Color;
            brush.Opacity = source.Opacity;
        }
        if (previewTint is not null) UpdateWindowTint(previewTint);
        refreshNativeCaption?.Invoke();
        refreshTrayTheme?.Invoke();
        if (currentView != View.Settings) Render();
    }
}
#endif
