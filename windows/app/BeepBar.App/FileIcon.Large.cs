using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.UI;
using Path = Microsoft.UI.Xaml.Shapes.Path;

namespace BeepBar.App;

internal static partial class FileIcon
{
    /// <summary>The folded page from MaterialsDocumentGlyph (#810), scaled to a square.</summary>
    public static FrameworkElement Large(Look look, CourseMaterialIconKey kind, long hue, double size)
    {
        var (label, color) = Kind(kind);
        var tint = look.Picture(hue);
        var white = new SolidColorBrush(Resource<Color>("TintWhite"));
        double width = size * .70;
        double height = size * .88;
        double fold = size * .20;
        double radius = size * .06;

        var glyph = new Grid { Width = size, Height = size, IsHitTestVisible = false };
        var paper = new Canvas
        {
            Width = width, Height = height,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        AutomationProperties.SetAccessibilityView(glyph, AccessibilityView.Raw);
        AutomationProperties.SetAccessibilityView(paper, AccessibilityView.Raw);
        glyph.Children.Add(paper);

        void Place(FrameworkElement element, double x, double y)
        {
            AutomationProperties.SetAccessibilityView(element, AccessibilityView.Raw);
            Canvas.SetLeft(element, x);
            Canvas.SetTop(element, y);
            paper.Children.Add(element);
        }

        // WinUI strokes centre on the path. Inset the contour by half the hairline as on macOS.
        const double hairline = .5;
        double inset = hairline / 2;
        double right = width - inset;
        double bottom = height - inset;
        var outline = new PathFigure { StartPoint = new(inset + radius, inset), IsClosed = true };
        outline.Segments.Add(new LineSegment { Point = new(right - fold, inset) });
        outline.Segments.Add(new LineSegment { Point = new(right, inset + fold) });
        outline.Segments.Add(new LineSegment { Point = new(right, bottom - radius) });
        outline.Segments.Add(new QuadraticBezierSegment { Point1 = new(right, bottom), Point2 = new(right - radius, bottom) });
        outline.Segments.Add(new LineSegment { Point = new(inset + radius, bottom) });
        outline.Segments.Add(new QuadraticBezierSegment { Point1 = new(inset, bottom), Point2 = new(inset, bottom - radius) });
        outline.Segments.Add(new LineSegment { Point = new(inset, inset + radius) });
        outline.Segments.Add(new QuadraticBezierSegment { Point1 = new(inset, inset), Point2 = outline.StartPoint });
        Place(new Path
        {
            Data = new PathGeometry { Figures = { outline } },
            Fill = look.Brush("Surface2"), Stroke = look.Brush("Hairline"), StrokeThickness = hairline,
        }, 0, 0);

        double foldRadius = radius * .6;
        var triangle = new PathFigure { StartPoint = new(0, 0), IsClosed = true };
        triangle.Segments.Add(new LineSegment { Point = new(fold, fold) });
        triangle.Segments.Add(new LineSegment { Point = new(foldRadius, fold) });
        triangle.Segments.Add(new QuadraticBezierSegment { Point1 = new(0, fold), Point2 = new(0, fold - foldRadius) });
        Place(new Path
        {
            Data = new PathGeometry { Figures = { triangle } },
            Fill = Look.Gradient(new(0, 1), new(1, 0),
                (0, Look.Mix(white.Color, tint.Color, look.IsDark ? .85 : .55)), (1, tint.Color)),
        }, width - fold, 0);

        double lineHeight = Math.Max(1.5, size * .03);
        double lineGap = size * .05;
        for (int line = 0; line < 4; line++)
        {
            Place(new Rectangle
            {
                Width = width * (line == 3 ? .36 : .58), Height = lineHeight,
                RadiusX = lineHeight / 2, RadiusY = lineHeight / 2,
                Fill = tint, Opacity = look.IsDark ? .32 : .22,
            }, width * .15, height * .30 + line * (lineHeight + lineGap));
        }

        var text = new TextBlock
        {
            Text = label, FontSize = Math.Max(7, size * .13), FontWeight = FontWeights.Black, Foreground = look.IsContrast ? look.OnFill : white,
            IsTextScaleFactorEnabled = false,
        };
        AutomationProperties.SetAccessibilityView(text, AccessibilityView.Raw);
        var badge = new Border
        {
            Child = text, Background = look.IsContrast ? look.Brush("Label") : Resource<Brush>($"{color}Brush"),
            CornerRadius = new CornerRadius(size * .035), Padding = new Thickness(size * .05, size * .012, size * .05, size * .012),
            HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Bottom,
            Margin = new Thickness((size - width) / 2 + width * .13, 0, 0, (size - height) / 2 + height * .12),
        };
        AutomationProperties.SetAccessibilityView(badge, AccessibilityView.Raw);
        glyph.Children.Add(badge);
        return glyph;
    }
}
