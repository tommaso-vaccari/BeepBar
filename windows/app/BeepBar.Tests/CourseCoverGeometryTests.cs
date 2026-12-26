using BeepBar.App;

namespace BeepBar.Tests;

public sealed class CourseCoverGeometryTests
{
    // #810 pins the compositions produced by macOS CourseGeneratedArt.
    [Fact]
    public void ShapesMatchSwiftForCourseOne()
    {
        AssertShapes(1,
        [
            new(true, 0.232976, 0.680568, 0.488109, 0.488109, 0.500000, 35.1332, 0, 0.871041),
            new(true, 0.569213, 0.769377, 0.583952, 0.583952, 0.500000, 45.5784, 2, 0.881954),
            new(false, 0.122461, 0.582659, 0.408853, 0.548444, 0.134530, 43.5724, 2, 0.596928),
            new(false, 0.555742, 0.333623, 0.330098, 0.206291, 0.366559, 83.6250, 2, 0.836401),
            new(false, 0.206490, 0.944019, 0.678017, 0.485024, 0.320054, 52.7977, 1, 0.739190),
        ]);
    }

    [Fact]
    public void ShapesMatchSwiftForCourse12345()
    {
        AssertShapes(12345,
        [
            new(true, 0.940290, 0.469868, 0.699596, 0.699596, 0.500000, 23.5312, 3, 0.889181),
            new(false, 0.386390, 0.077220, 0.664000, 0.421609, 0.206005, 24.4975, 3, 0.624653),
            new(false, 0.870130, 0.961615, 0.646549, 0.727319, 0.219411, 2.5991, 1, 0.595333),
            new(true, 0.567656, 0.029632, 0.762953, 0.762953, 0.500000, 77.0904, 3, 0.803109),
            new(true, 0.294761, 0.778625, 0.627674, 0.627674, 0.500000, 59.6851, 0, 0.643152),
        ]);
    }

    [Fact]
    public void AbbreviationSeedAndFirstShapeMatchSwift()
    {
        ulong seed = CourseCoverGeometry.Seed(null, "NAML");
        Assert.Equal(0xd9adb7c5f275e791UL, seed);

        CoverShape shape = CourseCoverGeometry.Shapes(seed)[0];
        Assert.True(shape.IsCircle);
        Assert.Equal(0.301255, shape.X, 1e-6);
        Assert.Equal(0.056420, shape.Y, 1e-6);
        Assert.Equal(0.762898, shape.Width, 1e-6);
        Assert.Equal(shape.Width, shape.Height);
        Assert.Equal(1, shape.Tone);
        Assert.Equal(0.585930, shape.Opacity, 1e-6);
    }

    [Fact]
    public void FallbackHashesUtf8Bytes()
    {
        Assert.Equal(0xe37627c6556be419UL, CourseCoverGeometry.Seed(null, "\u00C9TL"));
        Assert.Equal(0xcbf29ce484222325UL, CourseCoverGeometry.Seed(null, ""));
    }

    [Fact]
    public void PresentIdTakesPrecedenceAndKeepsItsBitPattern()
    {
        Assert.Equal(12345UL, CourseCoverGeometry.Seed(12345, "NAML"));
        Assert.Equal(0UL, CourseCoverGeometry.Seed(0, "NAML"));
        Assert.Equal(ulong.MaxValue, CourseCoverGeometry.Seed(-1, "NAML"));
        Assert.Equal(0x8000000000000000UL, CourseCoverGeometry.Seed(long.MinValue, "NAML"));
    }

    private static void AssertShapes(ulong seed, CoverShape[] expected)
    {
        CoverShape[] actual = CourseCoverGeometry.Shapes(seed);
        Assert.Equal(expected.Length, actual.Length);
        for (int i = 0; i < expected.Length; i++)
        {
            Assert.Equal(expected[i].IsCircle, actual[i].IsCircle);
            Assert.Equal(expected[i].X, actual[i].X, 1e-6);
            Assert.Equal(expected[i].Y, actual[i].Y, 1e-6);
            Assert.Equal(expected[i].Width, actual[i].Width, 1e-6);
            Assert.Equal(expected[i].Height, actual[i].Height, 1e-6);
            Assert.Equal(expected[i].Corner, actual[i].Corner, 1e-6);
            Assert.Equal(expected[i].Rotation, actual[i].Rotation, 1e-4);
            Assert.Equal(expected[i].Tone, actual[i].Tone);
            Assert.Equal(expected[i].Opacity, actual[i].Opacity, 1e-6);
        }
    }
}
