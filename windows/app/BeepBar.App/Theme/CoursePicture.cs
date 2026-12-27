namespace BeepBar.App;

/// <summary>A decoded picture: premultiplied BGRA, no row padding.</summary>
internal sealed class CoursePicture(int width, int height, byte[] pixels)
{
    /// <summary>As the Mac's: what is larger is not decoded, and the longest side that is kept.</summary>
    internal const ulong MostPoints = 40_000_000;
    internal const int LongestSide = 512;

    public int Width => width;
    public int Height => height;
    public byte[] Pixels => pixels;

    /// <summary>The size to decode a picture at, null when it is not decoded.</summary>
    internal static (uint Width, uint Height)? Fit(uint wide, uint high)
    {
        if (wide == 0 || high == 0 || (ulong)wide * high > MostPoints) return null;
        double scale = Math.Min(1, LongestSide / (double)Math.Max(wide, high));
        return ((uint)Math.Max(1, Math.Round(wide * scale)), (uint)Math.Max(1, Math.Round(high * scale)));
    }

    /// <summary>The middle of the picture as a square of <paramref name="side"/> points over a colour. Each point is the mean of those it covers.</summary>
    internal byte[] Square(int side, byte blue, byte green, byte red)
    {
        int crop = Math.Min(width, height), left = (width - crop) / 2, top = (height - crop) / 2;
        var square = new byte[side * side * 4];
        for (int y = 0; y < side; y++)
        for (int x = 0; x < side; x++)
        {
            var (y0, y1) = Covered(y);
            var (x0, x1) = Covered(x);
            int b = 0, g = 0, r = 0, a = 0;
            for (int row = top + y0; row < top + y1; row++)
            for (int p = (row * width + left + x0) * 4, end = p + (x1 - x0) * 4; p < end; p += 4)
                (b, g, r, a) = (b + pixels[p], g + pixels[p + 1], r + pixels[p + 2], a + pixels[p + 3]);
            int count = (y1 - y0) * (x1 - x0), to = (y * side + x) * 4;
            double behind = 1 - a / (255.0 * count);
            square[to] = Mix(b, blue);
            square[to + 1] = Mix(g, green);
            square[to + 2] = Mix(r, red);
            square[to + 3] = byte.MaxValue;

            byte Mix(int sum, byte under) => (byte)Math.Min(255, Math.Round(sum / (double)count + under * behind));
        }
        return square;

        (int From, int To) Covered(int at)
        {
            int from = (int)((long)at * crop / side);
            return (from, Math.Max(from + 1, (int)((long)(at + 1) * crop / side)));
        }
    }
}
