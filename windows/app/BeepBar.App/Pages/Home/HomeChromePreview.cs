#if DEBUG
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

internal sealed partial class HomePreview
{
    private const double CaptionHeight = 40;
    private const double CaptionWidth = 46;
    private Button? searchTrigger;
    private Flyout? searchFlyout;

    private Button BuildSearchTrigger()
    {
        searchFlyout = new Flyout { Content = search, Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.Bottom };
        searchFlyout.Opened += (_, _) => search.Focus(FocusState.Keyboard);
        searchTrigger = TrayButton(Symbol.Find, S("search_courses_lessons_and_files_fdc523"), null, 36);
        searchTrigger.IsEnabled = true;
        searchTrigger.Flyout = searchFlyout;
        AutomationProperties.SetAutomationId(searchTrigger, "titlebar.search");
        return searchTrigger;
    }

    private void OpenSearch()
    {
        if (searchTrigger is not null) searchFlyout?.ShowAt(searchTrigger);
    }

    private void AddCapturedCaption(Grid root, bool canMaximize = true)
    {
        // Windows draws the real caption controls outside the XAML tree captured by RenderTargetBitmap.
        // The capture-only symbols preserve their location without intercepting native window commands.
        var commands = new StackPanel
        {
            Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Top, Height = CaptionHeight, IsHitTestVisible = false,
        };
        foreach (string glyph in new[] { "\uE921", "\uE922", "\uE8BB" })
        {
            commands.Children.Add(new Border
            {
                Width = CaptionWidth, Height = CaptionHeight,
                Child = new FontIcon
                {
                    Glyph = glyph, FontSize = (double)Application.Current.Resources["BbTypeCaptionSize"],
                    Foreground = Brush("BbLabelBrush"),
                    Opacity = !canMaximize && glyph == "\uE922" ? .45 : 1,
                },
            });
        }
        AutomationProperties.SetAutomationId(commands, "titlebar.caption");
        root.Children.Add(commands);
    }

    private Grid BuildWindowTint(bool onboarding = false)
    {
        bool dark = navigation.RequestedTheme == ElementTheme.Dark;
        var layers = new Grid { IsHitTestVisible = false };
        Grid.SetRowSpan(layers, onboarding ? 3 : 2);
        // The window and first-run boards share the palette, with different light sources in win.css.
        if (onboarding)
        {
            AddLight("BbTint2Brush", 1, 1, .60, .55, .40, .72);
            AddLight("BbTint3Brush", 0, 1, .70, .55, .45, .72);
            AddLight("BbTint1Brush", .50, .20, .46, .34, dark ? .55 : .70, .72);
        }
        else
        {
            AddLight("BbTint3Brush", 1, 1, .70, .60, dark ? .50 : .55, .70);
            AddLight("BbTint2Brush", 1, 0, .60, .55, .55, .70);
            AddLight("BbTint1Brush", 0, 0, .75, .60, dark ? .70 : .80, dark ? .70 : .72);
        }
        return layers;

        void AddLight(string key, double x, double y, double radiusX, double radiusY, double opacity, double fade)
        {
            var color = ((SolidColorBrush)Brush(key)).Color;
            color.A = (byte)Math.Round(byte.MaxValue * opacity);
            var clear = color;
            clear.A = 0;
            var glow = new RadialGradientBrush
            {
                Center = new(x, y), GradientOrigin = new(x, y), RadiusX = radiusX, RadiusY = radiusY,
            };
            glow.GradientStops.Add(new GradientStop { Offset = 0, Color = color });
            glow.GradientStops.Add(new GradientStop { Offset = fade, Color = clear });
            glow.GradientStops.Add(new GradientStop { Offset = 1, Color = clear });
            layers.Children.Add(new Border { Background = glow });
        }
    }

    private static PathIcon PreviewPlayGlyph(Brush? foreground = null)
    {
        // The filled triangle is drawn from the local origin so small buttons never clip it.
        var figure = new PathFigure { StartPoint = new(0, 0), IsClosed = true, IsFilled = true };
        figure.Segments.Add(new LineSegment { Point = new(9, 6) });
        figure.Segments.Add(new LineSegment { Point = new(0, 12) });
        var geometry = new PathGeometry();
        geometry.Figures.Add(figure);
        var glyph = new PathIcon { Data = geometry, Width = 9, Height = 12 };
        if (foreground is not null) glyph.Foreground = foreground;
        return glyph;
    }

    private SolidColorBrush WhitePlaybackGlyph => (SolidColorBrush)SlidePalette["BbOnAccentBrush"];

    private static IconElement PlaybackGlyph(bool playing) => playing
        ? new FontIcon { Glyph = "\uE769", FontSize = (double)Application.Current.Resources["BbTypeBodySize"] }
        : PreviewPlayGlyph();
}
#endif
