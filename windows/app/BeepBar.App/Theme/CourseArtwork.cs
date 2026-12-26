using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Foundation;
using Windows.UI;

namespace BeepBar.App;

/// <summary>Small generated tiles follow the Mac seed and palette. Each visual contains one bitmap.</summary>
internal static class CourseArtwork
{
    private const int CacheCapacity = 96;
    private const double LabelInset = 3;
    private static readonly Dictionary<ArtworkKey, Task<WriteableBitmap>> Pictures = [];

    private readonly record struct ArtworkKey(ulong Seed, Color Base, Color Neighbour, int Pixels, double Radius);

    internal static void Clear() => Pictures.Clear();

    internal static Border Tile(Look look, long id, string abbreviation, long hue, double size, double radius, bool showLabel = false)
    {
        var fill = look.Course(hue);
        var image = new Image { Stretch = Stretch.Fill, IsHitTestVisible = false };
        var layers = new Grid { Children = { image } };
        var tile = new Border { Width = size, Height = size, CornerRadius = new CornerRadius(radius), Background = fill, Child = layers, IsHitTestVisible = false };
        AutomationProperties.SetAccessibilityView(tile, AccessibilityView.Raw);
        AutomationProperties.SetAccessibilityView(image, AccessibilityView.Raw);

        if (showLabel && abbreviation.Length != 0)
        {
            var label = new TextBlock
            {
                Text = abbreviation, CharacterSpacing = 20, FontWeight = FontWeights.Bold, IsTextScaleFactorEnabled = false,
                Foreground = look.Brush("OnAccent"), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
            };
            AutomationProperties.SetAccessibilityView(label, AccessibilityView.Raw);
            for (double points = 10.5; points >= 7; points -= .5)
            {
                label.FontSize = points;
                label.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
                if (Math.Ceiling(label.DesiredSize.Width) > size - 2 * LabelInset) continue;
                layers.Children.Add(label);
                break;
            }
        }

        Attach(tile, source => image.Source = source, look, id, abbreviation, hue, size, radius);
        return tile;
    }

    internal static ImageIcon Icon(Look look, long id, string abbreviation, long hue, double size, double radius)
    {
        var image = new ImageIcon { Width = size, Height = size, IsHitTestVisible = false };
        AutomationProperties.SetAccessibilityView(image, AccessibilityView.Raw);
        Attach(image, source => image.Source = source, look, id, abbreviation, hue, size, radius);
        return image;
    }

    private static void Attach(FrameworkElement element, Action<WriteableBitmap> display, Look look, long id, string abbreviation, long hue, double size, double radius)
    {
        Color fill = look.Course(hue).Color;
        Color neighbour = look.Course(hue + 1).Color;
        ulong seed = CourseCoverGeometry.Seed(id, abbreviation);
        XamlRoot? root = null;
        int shown = 0;
        element.Loaded += (_, _) =>
        {
            if (root is not null) root.Changed -= Rescale;
            root = element.XamlRoot;
            if (root is null) return;
            root.Changed += Rescale;
            Draw();
        };
        // The root outlives its tiles. Moving a tile raises Unloaded after Loaded.
        element.Unloaded += (_, _) =>
        {
            if (element.IsLoaded || root is null) return;
            root.Changed -= Rescale;
            root = null;
        };

        void Rescale(XamlRoot sender, XamlRootChangedEventArgs args) => Draw();

        async void Draw()
        {
            int pixels = Math.Clamp((int)Math.Ceiling(size * root!.RasterizationScale), 1, 200);
            if (pixels == shown) return; // the root also changes with every size of the window
            shown = pixels;
            var key = new ArtworkKey(seed, fill, neighbour, pixels, radius / size);
            if (!Pictures.TryGetValue(key, out var picture))
            {
                if (Pictures.Count >= CacheCapacity) Pictures.Clear();
                Pictures[key] = picture = CreateBitmap(key);
            }
            try
            {
                var bitmap = await picture;
                if (pixels == shown) display(bitmap);
            }
            catch (Exception error) when (error is not OutOfMemoryException)
            {
                // Only a decoration: the plain colour stays, and the next tile tries again.
                Pictures.Remove(key);
                shown = 0;
            }
        }
    }

#if DEBUG
    internal static Task ReadyForCapture() => Task.WhenAll(Pictures.Values);
#endif

    private static async Task<WriteableBitmap> CreateBitmap(ArtworkKey key)
    {
        byte[] pixels = await Task.Run(() => Paint(key));
        var bitmap = new WriteableBitmap(key.Pixels, key.Pixels);
        using var buffer = bitmap.PixelBuffer.AsStream();
        buffer.Write(pixels);
        bitmap.Invalidate();
        return bitmap;
    }

    /// <summary>The four colours of the shapes, by <see cref="CoverShape.Tone"/>.</summary>
    internal static Color[] Tones(Color color, Color neighbour) =>
    [
        Look.Mix(color, Microsoft.UI.Colors.White, .30), Look.Mix(color, Microsoft.UI.Colors.Black, .24),
        Look.Mix(neighbour, Microsoft.UI.Colors.White, .28), Look.Mix(neighbour, Microsoft.UI.Colors.Black, .20),
    ];

    private static byte[] Paint(ArtworkKey key)
    {
        int side = key.Pixels;
        var pixels = new byte[side * side * 4];
        for (int p = 0; p < pixels.Length; p += 4) SetRgb(pixels, p, key.Base);

        var tones = Tones(key.Base, key.Neighbour);
        foreach (var shape in CourseCoverGeometry.Shapes(key.Seed))
        {
            double cx = shape.X * side, cy = shape.Y * side;
            double width = shape.Width * side / 2, height = shape.Height * side / 2;
            double radius = Math.Min(width, height) * 2 * shape.Corner;
            double angle = shape.Rotation * Math.PI / 180;
            var (sin, cos) = Math.SinCos(angle);
            var color = tones[shape.Tone];
            double boundsX = cos * width + sin * height + 1;
            double boundsY = sin * width + cos * height + 1;
            int top = Math.Max(0, (int)Math.Floor(cy - boundsY));
            int bottom = Math.Min(side, (int)Math.Ceiling(cy + boundsY));
            int left = Math.Max(0, (int)Math.Floor(cx - boundsX));
            int right = Math.Min(side, (int)Math.Ceiling(cx + boundsX));
            for (int y = top; y < bottom; y++)
            for (int x = left; x < right; x++)
            {
                double dx = x + .5 - cx, dy = y + .5 - cy;
                double distance = shape.IsCircle ? Math.Sqrt(dx * dx + dy * dy) - width
                    : RoundedRectangleDistance(dx * cos + dy * sin, dy * cos - dx * sin, width, height, radius);
                double opacity = Math.Clamp(.5 - distance, 0, 1) * shape.Opacity;
                if (opacity == 0) continue;
                int p = (y * side + x) * 4;
                var existing = Color.FromArgb(255, pixels[p + 2], pixels[p + 1], pixels[p]);
                SetRgb(pixels, p, Look.Mix(existing, color, opacity));
            }
        }
        double half = side / 2.0;
        for (int y = 0; y < side; y++)
        for (int x = 0; x < side; x++)
        {
            int p = (y * side + x) * 4;
            if (Math.Abs(x + .5 - half) <= half - key.Radius * side || Math.Abs(y + .5 - half) <= half - key.Radius * side)
            {
                pixels[p + 3] = byte.MaxValue;
                continue;
            }
            double distance = RoundedRectangleDistance(x + .5 - half, y + .5 - half, half, half, key.Radius * side);
            double opacity = Math.Clamp(.5 - distance, 0, 1);
            pixels[p] = (byte)Math.Round(pixels[p] * opacity);
            pixels[p + 1] = (byte)Math.Round(pixels[p + 1] * opacity);
            pixels[p + 2] = (byte)Math.Round(pixels[p + 2] * opacity);
            pixels[p + 3] = (byte)Math.Round(byte.MaxValue * opacity);
        }
        return pixels;
    }

    private static void SetRgb(byte[] pixels, int start, Color color)
    {
        pixels[start] = color.B;
        pixels[start + 1] = color.G;
        pixels[start + 2] = color.R;
    }

    private static double RoundedRectangleDistance(double x, double y, double halfWidth, double halfHeight, double radius)
    {
        double dx = Math.Abs(x) - halfWidth + radius, dy = Math.Abs(y) - halfHeight + radius;
        double outsideX = Math.Max(0, dx), outsideY = Math.Max(0, dy);
        return Math.Sqrt(outsideX * outsideX + outsideY * outsideY) + Math.Min(0, Math.Max(dx, dy)) - radius;
    }
}
