using System.Text.RegularExpressions;
using System.Xml.Linq;
using BeepBar.App;

namespace BeepBar.Tests;

/// <summary>The contrast themes of Windows (#850). The pairs of system colours are checked with the generator, in test_gen_tokens.py.</summary>
public sealed class ContrastTests
{
    private static readonly XNamespace X = "http://schemas.microsoft.com/winfx/2006/xaml";

    [Theory]
    [InlineData(false, false, "Light")]
    [InlineData(false, true, "Dark")]
    [InlineData(true, false, "HighContrast")]
    [InlineData(true, true, "HighContrast")]
    public void AContrastThemeGoesBeforeLightAndDark(bool isContrast, bool isDark, string dictionary) =>
        Assert.Equal(dictionary, Contrast.Dictionary(isContrast, isDark));

    [Fact]
    public void ScreensDrawAgainWhenItComesChangesAndGoesAndNotWithoutIt()
    {
        int drawn = 0;
        void Draw() => drawn++;
        Contrast.Changed += Draw;
        try
        {
            Contrast.Read(false); // the colours of Windows changed, and no contrast theme is on
            Assert.Equal((0, 0, false), (drawn, Contrast.Version, Contrast.IsOn));
            Contrast.Read(true);
            Contrast.Read(true); // another contrast theme
            Assert.Equal((2, 2, true), (drawn, Contrast.Version, Contrast.IsOn));
            Contrast.Read(false);
            Contrast.Read(false);
            Assert.Equal((3, 3, false), (drawn, Contrast.Version, Contrast.IsOn));
        }
        finally { Contrast.Changed -= Draw; }
    }

    [Fact]
    public void EveryColourOfEveryPaletteHasOneInAContrastTheme()
    {
        var contrast = Keys("HighContrast.xaml", "HighContrast");
        string[] palettes = Directory.GetFiles(Path.Combine(AppContext.BaseDirectory, "Palettes"), "Palette.*.xaml");
        Assert.Equal(6, palettes.Length);
        foreach (string palette in palettes) Assert.Empty(Keys(Path.GetFileName(palette), "Light").Except(contrast));
        Assert.Empty(Keys("Tokens.xaml", "Light").Except(contrast));
        // A palette of the user is made of the same keys, see Look.Make.
        Assert.Empty(PaletteMaker.Controls.Select(control => control.Key).Except(contrast));
    }

    [Fact]
    public void AContrastThemeHasNoColourOfItsOwn() =>
        Assert.All(XDocument.Load(File("HighContrast.xaml")).Descendants().Where(entry => entry.Attribute("Color") is not null),
            entry => Assert.Matches(new Regex(@"^\{ThemeResource SystemColor\w+Color\}$"), entry.Attribute("Color")!.Value));

    private static string File(string name) => Path.Combine(AppContext.BaseDirectory, "Palettes", name);

    private static HashSet<string> Keys(string file, string theme) =>
        [.. XDocument.Load(File(file)).Descendants().Single(entry => (string?)entry.Attribute(X + "Key") == theme).Elements().Select(entry => entry.Attribute(X + "Key")!.Value)];
}
