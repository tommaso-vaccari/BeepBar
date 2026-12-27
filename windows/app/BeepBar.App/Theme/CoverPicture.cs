using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;

namespace BeepBar.App;

/// <summary>
/// The picture of a course as large as its box and in the light colours in both themes, as in the Mac's mosaic. Drawn with
/// shapes and not as a bitmap: it follows the window without being painted again. It does not clip: its box has to.
/// </summary>
internal sealed partial class CoverPicture : Canvas
{
    private readonly (Shape View, CoverShape Place)[] _shapes;

    public CoverPicture(Look look, long id, string abbreviation, long hue)
    {
        var color = look.CourseFill(hue);
        var tones = CourseArtwork.Tones(color.Color, look.CourseFill(hue + 1).Color);
        (Background, IsHitTestVisible) = (color, false);
        _shapes = Array.ConvertAll(CourseCoverGeometry.Shapes(CourseCoverGeometry.Seed(id, abbreviation)), place => (Of(place), place));
        foreach (var (view, _) in _shapes) Children.Add(view);
        SizeChanged += (_, e) => Fit(e.NewSize.Width, e.NewSize.Height);

        Shape Of(CoverShape place)
        {
            Shape shape = place.IsCircle ? new Ellipse() : new Rectangle();
            shape.Fill = new SolidColorBrush(tones[place.Tone]) { Opacity = place.Opacity };
            (shape.RenderTransformOrigin, shape.RenderTransform) = (new(.5, .5), new RotateTransform { Angle = place.Rotation });
            return shape;
        }
    }

    /// <summary>Dark at the top and more at the bottom, where the words are.</summary>
    public static LinearGradientBrush Shade()
    {
        var black = Microsoft.UI.Colors.Black;
        return Look.Gradient(new(0, 0), new(0, 1), (0, Alpha(.34)), (.36, Alpha(0)), (1, Alpha(.78)));

        Windows.UI.Color Alpha(double share) => black with { A = (byte)(255 * share) };
    }

    /// <summary>Behind a sign on the picture.</summary>
    public static SolidColorBrush Badge() => new(Microsoft.UI.Colors.Black) { Opacity = .5 };

    private void Fit(double width, double height)
    {
        double side = Math.Max(width, height);
        foreach (var (view, place) in _shapes)
        {
            (view.Width, view.Height) = (place.Width * side, place.Height * side);
            if (view is Rectangle box) box.RadiusX = box.RadiusY = Math.Min(view.Width, view.Height) * place.Corner;
            SetLeft(view, place.X * width - view.Width / 2);
            SetTop(view, place.Y * height - view.Height / 2);
        }
    }
}
