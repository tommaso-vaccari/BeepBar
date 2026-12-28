using System.Text;
using System.Globalization;
using System.Numerics;
using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.UI;

namespace BeepBar.App;

/// <summary>
/// The icons of the navigation, from the boards: the system's font has other ones. They are 24 by 24, and the row makes them smaller.
/// A PathIcon only fills, so these are the outlines of the boards' lines (1.6 wide, round).
/// </summary>
internal static class ShellIcons
{
    public static PathIcon Home() => Icon("M12.5,3.38L20.5,9.88C20.69,10.03 20.8,10.26 20.8,10.5L20.8,19C20.8,19.99 19.99,20.8 19,20.8L14.5,20.8C14.06,20.8 13.7,20.44 13.7,20L13.7,15.3L10.3,15.3L10.3,20C10.3,20.44 9.94,20.8 9.5,20.8L5,20.8C4.01,20.8 3.2,19.99 3.2,19L3.2,10.5C3.2,10.26 3.31,10.03 3.5,9.88L11.5,3.38C11.79,3.14 12.21,3.14 12.5,3.38ZM4.8,10.88L4.8,19C4.8,19.11 4.89,19.2 5,19.2L8.7,19.2L8.7,14.5C8.7,14.06 9.06,13.7 9.5,13.7L14.5,13.7C14.94,13.7 15.3,14.06 15.3,14.5L15.3,19.2L19,19.2C19.11,19.2 19.2,19.11 19.2,19L19.2,10.88L12,5.03Z");
    public static PathIcon Bookmark(bool isFilled = false) => Icon(isFilled ? BookmarkEdge : BookmarkEdge + "M7,4.3C6.89,4.3 6.8,4.39 6.8,4.5L6.8,19.01L11.56,15.83C11.82,15.66 12.18,15.66 12.44,15.83L17.2,19.01L17.2,4.5C17.2,4.39 17.11,4.3 17,4.3Z");
    private const string BookmarkEdge = "M18.8,4.5L18.8,20.5C18.8,21.14 18.09,21.52 17.56,21.17L12,17.46L6.44,21.17C5.91,21.52 5.2,21.14 5.2,20.5L5.2,4.5C5.2,3.51 6.01,2.7 7,2.7L17,2.7C17.99,2.7 18.8,3.51 18.8,4.5Z";
    public static PathIcon Tray() => Icon("M18.56,4.76L21.26,13.26C21.26,13.26 21.27,13.27 21.27,13.27C21.27,13.29 21.28,13.31 21.28,13.33C21.28,13.34 21.28,13.34 21.28,13.34C21.29,13.37 21.29,13.39 21.3,13.41C21.3,13.42 21.3,13.42 21.3,13.42C21.3,13.45 21.3,13.47 21.3,13.5L21.3,19C21.3,19.99 20.49,20.8 19.5,20.8L4.5,20.8C3.51,20.8 2.7,19.99 2.7,19L2.7,13.5C2.7,13.47 2.7,13.45 2.7,13.42C2.7,13.42 2.7,13.42 2.7,13.41C2.71,13.39 2.71,13.37 2.72,13.34C2.72,13.34 2.72,13.34 2.72,13.33C2.72,13.31 2.73,13.29 2.73,13.27C2.73,13.27 2.74,13.26 2.74,13.26L5.44,4.76C5.54,4.43 5.85,4.2 6.2,4.2L17.8,4.2C18.15,4.2 18.46,4.43 18.56,4.76ZM15.99,14.3L15.22,15.86C15.08,16.13 14.8,16.3 14.5,16.3L9.5,16.3C9.2,16.3 8.92,16.13 8.78,15.86L8.01,14.3L4.3,14.3L4.3,19C4.3,19.11 4.39,19.2 4.5,19.2L19.5,19.2C19.61,19.2 19.7,19.11 19.7,19L19.7,14.3ZM6.79,5.8L4.59,12.7L8.5,12.7C8.8,12.7 9.08,12.87 9.22,13.14L9.99,14.7L14.01,14.7L14.78,13.14C14.92,12.87 15.2,12.7 15.5,12.7L19.41,12.7L17.21,5.8Z");

    /// <summary>The cloud of the boards, on their 24 by 24, with its curves in short lines.</summary>
    private static readonly Vector2[] Cloud =
    [
        new(7f, 18f), new(17f, 18f), new(18.4f, 17.68f), new(19.59f, 16.9f), new(20.43f, 15.74f), new(20.81f, 14.36f), new(20.68f, 12.93f),
        new(20.06f, 11.64f), new(19.02f, 10.66f), new(17.7f, 10.1f), new(16.91f, 8.51f), new(15.69f, 7.22f), new(14.15f, 6.34f), new(12.42f, 5.95f),
        new(10.65f, 6.09f), new(9f, 6.74f), new(7.61f, 7.84f), new(6.6f, 9.3f), new(5.12f, 9.63f), new(3.85f, 10.45f), new(2.93f, 11.65f),
        new(2.48f, 13.09f), new(2.55f, 14.6f), new(3.13f, 16f), new(4.16f, 17.11f), new(5.5f, 17.81f),
    ];

    /// <summary>
    /// The tile of a course that is not synced (.th.off). Every row can show the same picture. Painted here, as the
    /// other tiles are: WinUI draws an SVG this small with hard edges.
    /// </summary>
    /// <param name="scale">Of the screen.</param>
    public static ImageSource OffTile(Look look, double scale)
    {
        int side = Math.Clamp((int)Math.Ceiling(24 * scale), 24, 120);
        float unit = side / 24f;
        Color fill = look.Brush("Fill2").Color, line = look.Brush("Hairline").Color, ink = look.Brush("Secondary").Color;
        var pixels = new byte[side * side * 4];
        for (int y = 0; y < side; y++)
        for (int x = 0; x < side; x++)
        {
            var point = new Vector2(x + .5f, y + .5f) / unit;
            var corner = Vector2.Abs(point - new Vector2(12)) - new Vector2(6);
            float edge = Vector2.Max(corner, Vector2.Zero).Length() + Math.Min(Math.Max(corner.X, corner.Y), 0) - 6;
            var onIcon = (point - new Vector2(6)) * 2;
            float cloud = Distance(onIcon, new(4, 4), new(20, 20));
            for (int i = 0; i < Cloud.Length; i++) cloud = Math.Min(cloud, Distance(onIcon, Cloud[i], Cloud[(i + 1) % Cloud.Length]));

            var color = Over(Over(Over(default, fill, Cover(edge)), line, Cover(Math.Abs(edge + .5f) - .5f)), ink, Cover((cloud - .8f) / 2));
            int p = (y * side + x) * 4;
            (pixels[p], pixels[p + 1], pixels[p + 2], pixels[p + 3]) = ((byte)Math.Round(color.Z), (byte)Math.Round(color.Y), (byte)Math.Round(color.X), (byte)Math.Round(color.W));
        }
        var bitmap = new WriteableBitmap(side, side);
        using var buffer = bitmap.PixelBuffer.AsStream();
        buffer.Write(pixels);
        bitmap.Invalidate();
        return bitmap;

        // How much of the pixel is inside a shape whose edge is this far.
        float Cover(float distance) => Math.Clamp(.5f - distance * unit, 0, 1);

        // Premultiplied, as the bitmap wants it.
        static Vector4 Over(Vector4 below, Color color, float cover)
        {
            float opacity = cover * color.A / 255;
            return below * (1 - opacity) + new Vector4(color.R, color.G, color.B, 255) * opacity;
        }
    }

    private static float Distance(Vector2 point, Vector2 from, Vector2 to)
    {
        var line = to - from;
        float along = Math.Clamp(Vector2.Dot(point - from, line) / line.LengthSquared(), 0, 1);
        return Vector2.Distance(point, from + along * line);
    }

    public static ImageIcon Tile(ImageSource picture)
    {
        var icon = new ImageIcon { Source = picture, Width = 24, Height = 24 };
        AutomationProperties.SetAccessibilityView(icon, AccessibilityView.Raw);
        return icon;
    }

    /// <summary>The cloud with a stroke through it, as on the tiles of the courses that are not synced.</summary>
    public static PathIcon CloudOff()
    {
        var all = new StringBuilder();
        for (int i = 0; i < Cloud.Length; i++) Line(Cloud[i], Cloud[(i + 1) % Cloud.Length]);
        Line(new(4, 4), new(20, 20));
        return Icon($"F1{all}");

        // A line of 1.6 with a round start: a PathIcon only fills.
        void Line(Vector2 from, Vector2 to)
        {
            var side = Vector2.Normalize(new(from.Y - to.Y, to.X - from.X)) * .8f;
            var (a, b, c, d) = (from + side, to + side, to - side, from - side);
            all.Append(CultureInfo.InvariantCulture, $"M{a.X:0.##},{a.Y:0.##}L{b.X:0.##},{b.Y:0.##}A.8,.8,0,0,0,{c.X:0.##},{c.Y:0.##}L{d.X:0.##},{d.Y:0.##}A.8,.8,0,0,0,{a.X:0.##},{a.Y:0.##}Z");
        }
    }

    public static Viewbox Bookmark(double size, Brush ink, bool isFilled = false)
    {
        var icon = Bookmark(isFilled);
        icon.Foreground = ink;
        return new Viewbox { Width = size, Height = size, Child = icon };
    }

    private static PathIcon Icon(string data) => new() { Width = 24, Height = 24, Data = (Geometry)XamlBindingHelper.ConvertValue(typeof(Geometry), data) };
}
