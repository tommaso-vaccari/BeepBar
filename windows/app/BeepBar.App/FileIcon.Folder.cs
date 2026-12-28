using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;

namespace BeepBar.App;

internal static partial class FileIcon
{
    /// <summary>The course-tinted MaterialsFolderGlyph (#810), scaled to a square.</summary>
    public static FrameworkElement LargeFolder(Look look, long hue, double size) => LargeFolder(look, look.Picture(hue).Color, size);

    /// <summary>A folder of no course, in the yellow of the folders of Windows.</summary>
    public static FrameworkElement PlainFolder(Look look, double size) => LargeFolder(look, look.Brush("Warn").Color, size);

    private static FrameworkElement LargeFolder(Look look, Color tint, double size)
    {
        Color white = Resource<Color>("TintWhite");
        Color black = Resource<Color>("TintBlack");
        bool dark = look.IsDark;
        var back = new SolidColorBrush(Look.Mix(black, tint, dark ? .62 : .92));
        Color frontTop = Look.Mix(white, tint, dark ? .82 : .58);
        Color frontBottom = Look.Mix(dark ? black : white, tint, dark ? .70 : .82);

        double width = size * .90;
        double height = size * .70;
        double radius = size * .09;
        double tabRadius = radius * .70;
        double frontHeight = height * .74;
        var corners = new CornerRadius(radius);

        var glyph = new Grid { Width = size, Height = size, IsHitTestVisible = false };
        var folder = new Grid
        {
            Width = width, Height = height,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        AutomationProperties.SetAccessibilityView(glyph, AccessibilityView.Raw);
        AutomationProperties.SetAccessibilityView(folder, AccessibilityView.Raw);
        glyph.Children.Add(folder);

        void AddPanel(Border panel)
        {
            AutomationProperties.SetAccessibilityView(panel, AccessibilityView.Raw);
            folder.Children.Add(panel);
        }

        AddPanel(new Border
        {
            Width = width * .42, Height = height * .20, Background = back,
            HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top,
            CornerRadius = new CornerRadius(tabRadius, tabRadius, 0, 0),
        });
        AddPanel(new Border
        {
            Height = height * .86, Background = back, CornerRadius = corners,
            VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, height * .12, 0, 0),
        });
        AddPanel(new Border
        {
            Height = frontHeight, CornerRadius = corners, VerticalAlignment = VerticalAlignment.Bottom,
            Background = Look.Gradient(new(0, 0), new(0, 1), (0, frontTop), (1, frontBottom)),
        });

        // Use the rounded front border to keep the highlight on its top edge and fade out by mid-panel.
        white.A = (byte)Math.Round(byte.MaxValue * (dark ? .18 : .55));
        Color clearWhite = white;
        clearWhite.A = 0;
        AddPanel(new Border
        {
            Height = frontHeight, CornerRadius = corners, VerticalAlignment = VerticalAlignment.Bottom,
            BorderBrush = Look.Gradient(new(0, 0), new(0, .5), (0, white), (1, clearWhite)),
            BorderThickness = new Thickness(Math.Max(.5, size / 96)),
        });

        Color outline = Look.Mix(black, tint, .65);
        outline.A = (byte)Math.Round(byte.MaxValue * (dark ? .35 : .18));
        AddPanel(new Border
        {
            Height = frontHeight, CornerRadius = corners, VerticalAlignment = VerticalAlignment.Bottom,
            BorderBrush = new SolidColorBrush(outline), BorderThickness = new Thickness(.5),
        });
        return glyph;
    }
}
