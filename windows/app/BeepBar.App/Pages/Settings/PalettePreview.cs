using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;

namespace BeepBar.App;

/// <summary>The window and the panel in small, in colours that are not in use. Made once: another colour only changes the brushes.</summary>
internal sealed partial class PalettePreview : UserControl
{
    private readonly Canvas _canvas = new() { Width = 224, Height = 126 };
    private readonly Dictionary<string, SolidColorBrush> _brushes = [];
    private readonly LinearGradientBrush _ground = Look.Gradient(new(0, 0), new(0, 1), (0, default), (1, default));
    private readonly RadialGradientBrush[] _halos = [Halo(.7, .6, .08, 0, .62), Halo(.6, .55, 1, .08, .6), Halo(.7, .7, .7, 1, .64), Halo(.5, .5, 0, 1, .6)];

    public PalettePreview(bool isDark, Func<string, string> text)
    {
        AutomationProperties.SetAccessibilityView(this, AccessibilityView.Raw); // a picture: the contrast is said in words
        Box(_ground, 0, 0, 224, 126, 0);
        foreach (var halo in _halos) Box(halo, 0, 0, 224, 126, 0);
        Box(Brush("Mica"), 8, 6, 146, 107, 4);
        Words("BeepBar", "Label", 12, 7, 5);
        Box(Brush("Selection"), 11, 17, 40, 9, 2);
        Box(Brush("Accent"), 11, 19.5, 1.5, 4, .7);
        int[] rows = [0, 0, 2, 1, 9, 3];
        for (int i = 0; i < rows.Length; i++)
        {
            double y = 17 + 11 * i;
            if (rows[i] > 0) Box(Brush(Course(rows[i])), 16, y + 2, 5, 5, 2);
            Box(Brush("Secondary"), rows[i] > 0 ? 24 : 16, y + 3.2, rows[i] > 0 ? 20 : 16, 2.5, 1.2, .6);
        }
        Box(Brush("Layer"), 54, 15, 100, 98, 3);
        Box(Brush("Surface"), 58, 19, 92, 90, 3);
        Words("Home", "Label", 63, 22, 8, true);
        for (int i = 0; i < 2; i++)
        {
            string course = Course(2 - i);
            double y = 35 + 15 * i;
            Box(Brush(course), 63, y, 82, 12, 2, .14);
            Box(Brush(course), 66, y + 3.5, 5, 5, 2);
            Box(Brush("Secondary"), 74, y + 4.8, 34 - 8 * i, 2.5, 1.2, .5);
        }
        Box(Brush("NewBackground"), 121, 37, 21, 8, 2);
        Words(text("new_373317"), "NewInk", 123, 37.6, 5);
        Box(Brush("Ok"), 120.5, 54.2, 3.5, 3.5, 1.7);
        Words(text("caught_up_6d0c8c"), "Secondary", 125.5, 52.6, 5);
        Box(Brush("Accent"), 108, 95, 37, 11, 2);
        Words(text("sync_36d337"), "OnAccent", 108, 96.9, 5.5, width: 37);
        for (int i = 0; i < 3; i++) Box(Brush("Label"), 137 + 5 * i, 10, 3, 1.2, .6);
        Box(Brush("Mica"), 0, 117, 224, 9, 0);
        for (int i = 0; i < 3; i++) Box(Brush(i == 2 ? "Accent" : "Secondary"), 102 + 7 * i, 119.5, i == 2 ? 6 : 4, 4, 1.2);
        Box(Brush("Secondary"), 206, 120.2, 12, 2.6, 1.3);

        Box(Brush("Acrylic"), 160, 9, 58, 104, 4);
        Box(Brush("Ok"), 164, 14.5, 4, 4, 2);
        Words(text("up_to_date_3ccfe4"), "Label", 171, 12.6, 5, true);
        Box(Brush(Course(2)), 164, 23, 50, 17, 2.5, .16);
        Words(text("resume_2f25ef"), "Secondary", 168, 24.6, 4.5);
        Box(Brush("Secondary"), 168, 34, 20, 2, 1, .5);
        Box(Brush(Course(2)), 203, 27.5, 8, 8, 4);
        for (int i = 0; i < 3; i++)
        {
            string course = Course(new[] { 1, 2, 9 }[i]);
            double y = 44 + 14 * i;
            Box(Brush(course), 164, y + 2, 6, 6, 2);
            Box(Brush("Secondary"), 173, y + 4, 12, 2, 1, .5);
            for (int bar = 0; bar < 6; bar++) Box(Brush(course), 199 + 2.6 * bar, y + 2, 1.6, 6, .5, bar < 4 ? 1 : .25);
        }
        Box(Brush("Hairline"), 164, 102, 50, .5, 0);
        Box(Brush("Secondary"), 172, 106, 20, 2, 1, .5);
        Content = new Border { CornerRadius = Look.SmallRadius, HorizontalAlignment = HorizontalAlignment.Left, MaxWidth = 426, RequestedTheme = isDark ? ElementTheme.Dark : ElementTheme.Light, Child = new Viewbox { Child = _canvas } };
    }

    public void Show(Dictionary<string, Rgb> colours, Rgb[] wall)
    {
        foreach (var (token, brush) in _brushes) brush.Color = PaletteEditor.Colour(colours[token]);
        for (int i = 0; i < 4; i++)
        {
            _halos[i].GradientStops[0].Color = PaletteEditor.Colour(wall[i]);
            _halos[i].GradientStops[1].Color = PaletteEditor.Colour(wall[i].With(0));
        }
        for (int i = 0; i < 2; i++) _ground.GradientStops[i].Color = PaletteEditor.Colour(wall[4 + i]);
    }

    private static string Course(int number) => $"Course{number:00}";
    private SolidColorBrush Brush(string token) => _brushes.TryGetValue(token, out var brush) ? brush : _brushes[token] = new SolidColorBrush();

    private static RadialGradientBrush Halo(double wide, double high, double x, double y, double end) => new() { Center = new(x, y), GradientOrigin = new(x, y), RadiusX = wide, RadiusY = high, GradientStops = { new(), new() { Offset = end } } };

    private void Box(Brush fill, double x, double y, double width, double height, double radius, double opacity = 1) =>
        Place(new Rectangle { Width = width, Height = height, RadiusX = radius, RadiusY = radius, Fill = fill, Opacity = opacity }, x, y);

    private void Words(string words, string ink, double x, double y, double size, bool isStrong = false, double width = double.NaN) =>
        Place(new TextBlock { Text = words, FontSize = size, Foreground = Brush(ink), IsTextScaleFactorEnabled = false, Width = width, TextAlignment = double.IsNaN(width) ? TextAlignment.Left : TextAlignment.Center, FontWeight = isStrong ? Microsoft.UI.Text.FontWeights.SemiBold : Microsoft.UI.Text.FontWeights.Normal }, x, y);

    private void Place(UIElement part, double x, double y)
    {
        Canvas.SetLeft(part, x);
        Canvas.SetTop(part, y);
        _canvas.Children.Add(part);
    }
}
