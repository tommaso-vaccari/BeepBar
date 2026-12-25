using System.Text;

namespace BeepBar.App;

internal readonly record struct CoverShape(
    bool IsCircle, double X, double Y, double Width, double Height,
    double Corner, double Rotation, int Tone, double Opacity);

internal static class CourseCoverGeometry
{
    internal static ulong Seed(long? courseId, string abbreviation)
    {
        if (courseId is { } id) return unchecked((ulong)id);

        // FNV-1a over UTF-8 keeps covers with no course ID stable across runtimes (#810).
        ulong hash = 0xcbf29ce484222325;
        foreach (byte value in Encoding.UTF8.GetBytes(abbreviation))
            hash = unchecked((hash ^ value) * 0x100000001b3);
        return hash;
    }

    internal static CoverShape[] Shapes(ulong seed)
    {
        // Match CourseGeneratedArt's wrapping SplitMix64 sequence and 53-bit conversion (#810).
        ulong state = unchecked(seed + 0x632BE59BD9B4E019);
        double Next()
        {
            unchecked
            {
                state += 0x9E3779B97F4A7C15;
                ulong z = state;
                z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9;
                z = (z ^ (z >> 27)) * 0x94D049BB133111EB;
                z ^= z >> 31;
                return (z >> 11) / (double)(1UL << 53);
            }
        }

        var shapes = new CoverShape[5];
        for (int i = 0; i < shapes.Length; i++)
        {
            // The sequence depends on the draw order. Circles skip the aspect and corner draws.
            bool circle = Next() < 0.5;
            double size = 0.3 + Next() * 0.5;
            double aspect = circle ? 1 : 0.6 + Next() * 0.8;
            double x = Next();
            double y = Next();
            double corner = circle ? 0.5 : 0.1 + Next() * 0.3;
            double rotation = Next() * 90;
            int tone = (i + (int)(Next() * 4)) % 4;
            double opacity = 0.55 + Next() * 0.35;
            shapes[i] = new(circle, x, y, size, size * aspect, corner, rotation, tone, opacity);
        }

        return shapes;
    }
}
