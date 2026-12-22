#if DEBUG
using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Graphics;

namespace BeepBar.App;

internal sealed partial class HomePreview
{
    private const double CaptionHeight = 40;
    private const double CaptionWidth = 46;
    private const double SearchCaptionGap = 6;
    private Button? searchTrigger;
    private Flyout? searchFlyout;
    private Action? refreshNativeCaption;

    private Button BuildSearchTrigger()
    {
        searchFlyout = new Flyout { Content = search, Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.Bottom };
        searchFlyout.Opened += (_, _) => search.Focus(FocusState.Keyboard);
        string label = S("search_courses_lessons_and_files_fdc523");
        searchTrigger = new Button
        {
            Width = 36, Height = 32, MinWidth = 0, MinHeight = 0, Padding = new Thickness(0),
            Margin = new Thickness(0, (CaptionHeight - 32) / 2, CaptionWidth * 3 + SearchCaptionGap, 0), BorderThickness = new Thickness(0),
            VerticalAlignment = VerticalAlignment.Top, HorizontalAlignment = HorizontalAlignment.Right,
            VerticalContentAlignment = VerticalAlignment.Center,
            HorizontalContentAlignment = HorizontalAlignment.Center,
            Background = new SolidColorBrush(Colors.Transparent),
            Content = new FontIcon { Glyph = "\uE721", FontSize = (double)Application.Current.Resources["BbTypeBodySize"], Foreground = Brush("BbLabelBrush") },
            Flyout = searchFlyout,
        };
        ToolTipService.SetToolTip(searchTrigger, label);
        AutomationProperties.SetName(searchTrigger, label);
        AutomationProperties.SetAutomationId(searchTrigger, "titlebar.search");
        return searchTrigger;
    }

    private void ConfigurePreviewChrome(Window window, Grid root, bool capturing)
    {
        if (!AppWindowTitleBar.IsCustomizationSupported()) return;
        var titleBar = window.AppWindow.TitleBar;
        refreshNativeCaption = UpdateCaptionInk;
        UpdateCaptionInk();
        window.Activated += (_, _) => UpdateCaptionInk();

        if (!capturing && searchTrigger is { } trigger)
        {
            var input = InputNonClientPointerSource.GetForWindowId(window.AppWindow.Id);
            trigger.Loaded += (_, _) => QueueSearchLayout();
            root.SizeChanged += (_, _) => QueueSearchLayout();
            window.Activated += (_, _) => QueueSearchLayout();

            void QueueSearchLayout() => window.DispatcherQueue.TryEnqueue(AlignSearch);

            void AlignSearch()
            {
                if (trigger.XamlRoot is not { } xamlRoot || root.ActualWidth <= 0 || titleBar.Height <= 0 || titleBar.RightInset <= 0) return;
                double scale = xamlRoot.RasterizationScale;
                double right = titleBar.RightInset / scale + SearchCaptionGap;
                double top = Math.Max(0, (titleBar.Height / scale - trigger.Height) / 2);
                trigger.Margin = new Thickness(0, top, right, 0);
                int x = (int)Math.Round((root.ActualWidth - right - trigger.Width) * scale);
                input.SetRegionRects(NonClientRegionKind.Passthrough,
                    [new RectInt32(x, (int)Math.Round(top * scale), (int)Math.Round(trigger.Width * scale), (int)Math.Round(trigger.Height * scale))]);
            }
        }

        void UpdateCaptionInk()
        {
            var ink = Brush("BbLabelBrush").Color;
            ink.A = byte.MaxValue;
            titleBar.ButtonForegroundColor = ink;
            titleBar.ButtonHoverForegroundColor = ink;
            titleBar.ButtonPressedForegroundColor = ink;
            titleBar.ButtonInactiveForegroundColor = Brush("BbSecondaryBrush").Color;
            titleBar.ButtonBackgroundColor = Colors.Transparent;
            titleBar.ButtonInactiveBackgroundColor = Colors.Transparent;
        }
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
        var layers = new Grid { IsHitTestVisible = false };
        Grid.SetRowSpan(layers, onboarding ? 3 : 2);
        UpdateWindowTint(layers, onboarding);
        return layers;
    }

    private void UpdateWindowTint(Grid layers, bool onboarding = false)
    {
        bool dark = navigation.RequestedTheme == ElementTheme.Dark;
        layers.Children.Clear();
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
