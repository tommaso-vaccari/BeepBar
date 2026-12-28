using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Windows.UI.ViewManagement;

namespace BeepBar.App;

/// <summary>
/// What a window has behind its pages: the palette's own Mica with a light in three corners, as on the boards (.win in win.css).
/// It is drawn once for a theme and does not move, so it costs nothing at rest. In a contrast theme Windows has the background.
/// </summary>
internal sealed partial class WindowBackdrop : Grid
{
    /// <summary>Where each light is, how far it goes as a share of the window, and its strength and end in the light and in the dark theme.</summary>
    private static readonly (string Tint, Point Centre, double Wide, double High, (double Strength, double End) Light, (double Strength, double End) Dark)[] Corners =
    [
        ("Tint1", new(0, 0), .75, .6, (.8, .72), (.7, .7)),
        ("Tint2", new(1, 0), .6, .55, (.55, .7), (.55, .7)),
        ("Tint3", new(1, 1), .7, .6, (.55, .7), (.5, .7)),
    ];

    private Look? _drawn;

    public WindowBackdrop()
    {
        IsHitTestVisible = false;
        foreach (var _ in Corners) Children.Add(new Border());
        Loaded += (_, _) => Draw();
        ActualThemeChanged += (_, _) => Draw();
    }

    /// <summary>Windows has the background, and this shows nothing.</summary>
    public static bool IsContrast => new AccessibilitySettings().HighContrast;

    /// <summary>Also asked for when a contrast theme comes or goes, which need not change the theme of the app.</summary>
    public void Draw()
    {
        bool contrast = IsContrast;
        Visibility = contrast ? Visibility.Collapsed : Visibility.Visible;
        var look = Look.Of(this);
        if (contrast || _drawn?.HasColoursOf(look) == true) return;
        _drawn = look;
        Background = look.Brush("Mica");
        for (int i = 0; i < Corners.Length; i++)
        {
            var (tint, centre, wide, high, light, dark) = Corners[i];
            var (strength, end) = look.IsDark ? dark : light;
            var color = look.Brush(tint).Color;
            ((Border)Children[i]).Background = new RadialGradientBrush
            {
                Center = centre, GradientOrigin = centre, RadiusX = wide, RadiusY = high,
                GradientStops =
                {
                    new GradientStop { Offset = 0, Color = Look.Fade(color, strength) },
                    new GradientStop { Offset = end, Color = Look.Fade(color, 0) },
                },
            };
        }
    }
}
