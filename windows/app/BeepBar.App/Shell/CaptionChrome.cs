using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Windows.UI;
using Windows.UI.ViewManagement;

namespace BeepBar.App;

internal static class CaptionChrome
{
    public const double SearchGap = 6;
    public const double CommandHeight = 28;

    public static double CommandTop(AppWindowTitleBar caption, double scale) =>
        Math.Max(0, (caption.Height / scale - CommandHeight) / 2);

    public static void ApplyColors(AppWindowTitleBar caption, ElementTheme theme, Color label)
    {
        // The native buttons can follow the Windows theme while their background is drawn by BeepBar.
        // Supply opaque ink for both window states. Let Windows own all colors in a contrast theme.
        bool highContrast = new AccessibilitySettings().HighContrast;
        label.A = byte.MaxValue;
        Color? ink = highContrast ? null : label;
        caption.PreferredTheme = highContrast ? default
            : theme == ElementTheme.Dark ? TitleBarTheme.Dark : TitleBarTheme.Light;
        caption.ButtonForegroundColor = caption.ButtonInactiveForegroundColor = ink;
        caption.ButtonHoverForegroundColor = caption.ButtonPressedForegroundColor = ink;
        caption.ButtonBackgroundColor = caption.ButtonInactiveBackgroundColor = highContrast ? null : Colors.Transparent;
    }
}
