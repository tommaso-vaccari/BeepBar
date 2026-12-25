using System.Globalization;
using System.Text.Json;
using System.Xml.Linq;
using BeepBar.App;

namespace BeepBar.Tests;

/// <summary>Fixtures/custom-palettes.json has what the design's own code gives for the same choices.</summary>
public sealed class CustomPaletteTests
{
    private static readonly Dictionary<(Palette, bool, string), uint> Shipped = Enum.GetValues<Palette>().Where(palette => palette != Palette.Custom).SelectMany(palette =>
    {
        XNamespace x = "http://schemas.microsoft.com/winfx/2006/xaml";
        return XDocument.Load(Path.Combine(AppContext.BaseDirectory, "Palettes", $"Palette.{palette}.xaml")).Descendants().Where(element => element.Name.LocalName == "Color" && ((string)element.Attribute(x + "Key")!).StartsWith("Bb", StringComparison.Ordinal))
            .Select(element => ((palette, (string)element.Parent!.Attribute(x + "Key")! == "Dark", ((string)element.Attribute(x + "Key")!)[2..^5]), uint.Parse(element.Value[1..], NumberStyles.HexNumber, CultureInfo.InvariantCulture)));
    }).ToDictionary();

    private static readonly PaletteMaker Maker = new((palette, isDark, token) => Shipped[(palette, isDark, token)]);
    private static readonly JsonElement[] Cases = [.. JsonDocument.Parse(File.ReadAllBytes(Path.Combine(AppContext.BaseDirectory, "Palettes", "custom-palettes.json"))).RootElement.EnumerateArray()];

    private static CustomPalette Read(JsonElement from) => new("Mia", Enum.Parse<Palette>(from.GetProperty("from").GetString()!), from.GetProperty("accent").GetString()!, from.GetProperty("tone").GetDouble(),
        Enum.Parse<Palette>(from.GetProperty("wall").GetString()!), from.GetProperty("intensity").GetDouble(), from.GetProperty("glass").GetDouble(), from.GetProperty("saturation").GetDouble());

    [Theory]
    [InlineData(0), InlineData(1), InlineData(2), InlineData(3), InlineData(4), InlineData(5)]
    public void Every_colour_is_the_designs(int index)
    {
        var palette = Read(Cases[index]);
        foreach (bool isDark in new[] { false, true })
        {
            var expected = Cases[index].GetProperty(isDark ? "dark" : "light").EnumerateObject().ToDictionary(token => token.Name, token => token.Value.GetString()!);
            if (isDark) expected["SystemAccentColorLight2"] = expected["SystemAccentColorLight3"] = expected["Accent"]; // as gen-tokens.py: the design has no WinUI controls
            var made = Maker.Make(palette, isDark);
            Assert.Equal(expected.Keys.Order(), made.Keys.Order());
            foreach (var (token, colour) in made)
                Assert.True(IsSame(colour.Argb, uint.Parse(expected[token], NumberStyles.HexNumber, CultureInfo.InvariantCulture)), $"{(isDark ? "dark" : "light")} {token}: {colour.Argb:X8}, the design has {expected[token]}");
        }
    }

    /// <summary>One step in a channel nobody can see: the shipped colours have a rounded alpha, the design's own code does not.</summary>
    private static bool IsSame(uint a, uint b) => Enumerable.Range(0, 4).All(i => Math.Abs((int)(a >> 8 * i & 255) - (int)(b >> 8 * i & 255)) <= 1);

    [Theory]
    [InlineData(0), InlineData(1), InlineData(2), InlineData(3), InlineData(4), InlineData(5)]
    public void So_are_the_contrast_and_the_correction(int index)
    {
        var palette = Read(Cases[index]);
        var (ratio, level) = Maker.Read(palette, Maker.Make(palette, false), Maker.Make(palette, true));
        Assert.Equal(Cases[index].GetProperty("worst").GetDouble(), ratio, .02);
        Assert.Equal(Cases[index].GetProperty("level").GetString() switch { "ok" => Legibility.Excellent, "mid" => Legibility.Good, _ => Legibility.Careful }, level);
        var check = Maker.Check(palette);
        Assert.Equal(Cases[index].GetProperty("ratio").GetDouble(), check.Ratio, .001);
        Assert.Equal((Cases[index].GetProperty("low").GetBoolean(), Cases[index].GetProperty("near").GetBoolean()), (check.IsLow, check.IsNearNew));
        Assert.Equal(Cases[index].GetProperty("fixed").GetString(), Maker.Fix(palette));
        var again = Maker.Check(palette with { Accent = Maker.Fix(palette) });
        Assert.False(again.IsLow || again.IsNearNew);
    }

    /// <summary>Look makes a dictionary with these keys, which takes the place of a file.</summary>
    [Fact]
    public void A_palette_sets_what_a_file_sets()
    {
        XNamespace x = "http://schemas.microsoft.com/winfx/2006/xaml";
        var file = XDocument.Load(Path.Combine(AppContext.BaseDirectory, "Palettes", "Palette.Nebbia.xaml")).Descendants().Where(element => element.Name.LocalName is "Color" or "SolidColorBrush").ToArray();
        foreach (bool isDark in new[] { false, true })
        {
            var expected = file.Where(element => (string)element.Parent!.Attribute(x + "Key")! == (isDark ? "Dark" : "Light")).ToDictionary(element => (string)element.Attribute(x + "Key")!, element => (string?)element.Attribute("Color") ?? element.Value);
            var tokens = Maker.Make(Maker.Start(Palette.Nebbia, ""), isDark).Keys;
            Assert.Equal(expected.Keys.Order(StringComparer.Ordinal), tokens.SelectMany(token => token.StartsWith("System", StringComparison.Ordinal) ? new[] { token } : [$"Bb{token}Color", $"Bb{token}Brush"]).Concat(PaletteMaker.Controls.Select(control => control.Key)).Order(StringComparer.Ordinal));
            Assert.All(PaletteMaker.Controls, control => Assert.Equal(expected[$"Bb{control.Token}Color"], expected[control.Key]));
        }
    }

    [Theory]
    [InlineData(0), InlineData(1), InlineData(2), InlineData(3), InlineData(4), InlineData(5)]
    public void Any_colour_is_corrected_at_once(int from)
    {
        var start = Maker.Start((Palette)from, "");
        var left = Enumerable.Range(0, 4096).Select(i => start with { Accent = $"#{(i >> 8) * 17:X2}{(i >> 4 & 15) * 17:X2}{(i & 15) * 17:X2}" })
            .Where(palette => Maker.Check(palette with { Accent = Maker.Fix(palette) }) is { IsLow: true } or { IsNearNew: true }).Select(palette => $"{palette.Accent} {Maker.Fix(palette)}").ToArray();
        Assert.True(left.Length == 0, $"{left.Length}: {string.Join(", ", left.Take(5))}");
    }

    [Fact]
    public void There_are_three_rows_of_colours_and_all_can_be_used()
    {
        Assert.Equal(24, Maker.Accents.Distinct().Count());
        Assert.Equal(("#14295C", "#533C87", "#006E89"), (Maker.Accents[0], Maker.Accents[8], Maker.Accents[23]));
        Assert.All(Maker.Accents, accent => Assert.False(Maker.Check(Maker.Start(Palette.Politecnico, "") with { Accent = accent }).IsLow));
    }

    [Fact]
    public void What_was_saved_stays_within_its_limits()
    {
        var palette = Maker.Start(Palette.Carta, "Mia");
        Assert.Equal(palette, CustomPalette.Known(palette));
        Assert.Equal(palette with { Tone = 1, Glass = 0, Accent = "#AABBCC" }, CustomPalette.Known(palette with { Tone = 9, Glass = -1, Accent = "aabbcc" }));
        Assert.Equal(CustomPalette.NameLength, CustomPalette.Known(palette with { Name = new('a', 500) })!.Name.Length);
        Assert.Null(CustomPalette.Known(palette with { Accent = "blue" }));
        Assert.Null(CustomPalette.Known(palette with { Accent = null! }));
        Assert.Null(CustomPalette.Known(palette with { From = Palette.Custom }));
        Assert.Null(CustomPalette.Known(palette with { Wall = (Palette)42 }));
    }
}
