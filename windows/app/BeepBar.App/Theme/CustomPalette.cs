using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace BeepBar.App;

/// <summary>The user's own palette: one of the app's, and what was changed in it. The numbers go from 0 to 1, the tone from -1 (cold) to 1 (warm).</summary>
/// <param name="From">Gives the colours of the states, the blue of «New» and the hues of the courses.</param>
/// <param name="Accent">#RRGGBB.</param>
/// <param name="Wall">The palette whose background shines through.</param>
internal sealed record CustomPalette(string Name, Palette From, string Accent, double Tone, Palette Wall, double Intensity = .5, double Glass = .5, double Saturation = .5)
{
    public const int NameLength = 40;

    /// <summary>Null for one that cannot be read, so that the rest of the file is kept.</summary>
    internal sealed class Reader : JsonConverter<CustomPalette?>
    {
        public override CustomPalette? Read(ref Utf8JsonReader reader, Type type, JsonSerializerOptions options)
        {
            using var saved = JsonDocument.ParseValue(ref reader);
            try { return saved.Deserialize<CustomPalette>(); }
            catch (JsonException) { return null; }
        }

        public override void Write(Utf8JsonWriter writer, CustomPalette? palette, JsonSerializerOptions options) => JsonSerializer.Serialize(writer, palette);
    }

    /// <summary>What was saved, within its limits; null when a part that nothing can replace is missing.</summary>
    public static CustomPalette? Known(CustomPalette? saved) => saved is null || PaletteMaker.Parse(saved.Accent) is not { } accent || !IsShipped(saved.From) || !IsShipped(saved.Wall) ? null : saved with
    {
        Name = saved.Name is { Length: > 0 } name ? name[..Math.Min(name.Length, NameLength)] : "BeepBar", Accent = accent.Hex,
        Tone = Within(saved.Tone, -1), Intensity = Within(saved.Intensity, 0), Glass = Within(saved.Glass, 0), Saturation = Within(saved.Saturation, 0),
    };

    private static bool IsShipped(Palette palette) => Enum.IsDefined(palette) && palette != Palette.Custom;
    private static double Within(double value, double least) => double.IsFinite(value) ? Math.Clamp(value, least, 1) : (least + 1) / 2;
}

/// <summary>One colour, with channels from 0 to 255 that are rounded only at the end.</summary>
internal readonly record struct Rgb(double R, double G, double B, double A = 1)
{
    public Rgb Rounded => new(Round(R), Round(G), Round(B), A);
    public string Hex => $"#{Round(R):X2}{Round(G):X2}{Round(B):X2}";
    public uint Argb => (uint)(Round(A * 255) << 24 | Round(R) << 16 | Round(G) << 8 | Round(B));
    public static Rgb From(uint argb) => new(argb >> 16 & 255, argb >> 8 & 255, argb & 255, (argb >> 24) / 255d);
    /// <summary>What the design writes: whole channels and three digits of alpha.</summary>
    public Rgb With(double alpha) => new(Round(R), Round(G), Round(B), Math.Round(alpha, 3, MidpointRounding.AwayFromZero));
    public Rgb Over(Rgb below) => Over(A, below);
    public Rgb Over(double alpha, Rgb below) => new(R * alpha + below.R * (1 - alpha), G * alpha + below.G * (1 - alpha), B * alpha + below.B * (1 - alpha));
    public Rgb Mix(Rgb other, double part) => new(R + (other.R - R) * part, G + (other.G - G) * part, B + (other.B - B) * part);
    private static int Round(double value) => (int)Math.Clamp(Math.Floor(value + .5), 0, 255);
}

internal enum Legibility { Careful, Good, Excellent }

/// <param name="Ratio">Of the text on a button in this colour.</param>
/// <param name="IsLow">Nobody should have to read that: it cannot be saved.</param>
/// <param name="IsNearNew">It can be taken for the blue of «New».</param>
internal readonly record struct AccentCheck(double Ratio, bool IsLow, bool IsNearNew);

/// <summary>
/// A palette made from the user's choices, as the boards make it (OKLCH). It is the design's own calculation: the tests compare every
/// colour with the ones it gives.
/// </summary>
/// <param name="shipped">A colour of a palette of the app: which one, whether of its dark half, and the name of its token.</param>
internal sealed class PaletteMaker(Func<Palette, bool, string, uint> shipped)
{
    private static readonly Rgb White = new(255, 255, 255);
    private const double Least = 4.5;

    /// <summary>The background of each palette, light and dark: four halos (top left, top right, bottom right, bottom left), then from top to bottom.</summary>
    private static readonly uint[][][] Walls =
    [
        [[0x9DB9EE, 0xF3DCC4, 0xB9C4F2, 0xA5DBE6, 0xE4EBF9, 0xEAF0FA], [0x123A85, 0x3A2A6B, 0x1B2D7A, 0x0B4A62, 0x060B19, 0x080D1C]],
        [[0x8FB6EE, 0xB9D1F7, 0xFFFFFF, 0x7FB0FF, 0xDFE9FB, 0x8FB6EE], [0x2F78F0, 0x1B4FB5, 0x3B8CFF, 0x173B86, 0x0A1530, 0x173B86]],
        [[0xF6D6AD, 0xF4B9A0, 0xE4C3CF, 0xC3D6B8, 0xF4EDE2, 0xF2EDE5], [0x5B3A22, 0x4D2A3F, 0x3A2B47, 0x24402F, 0x15100C, 0x17110D]],
        [[0xB9CDE8, 0xE6D9D6, 0xC3CFE6, 0xB6DAD6, 0xE8EDF3, 0xECEFF4], [0x25405E, 0x2E3550, 0x1C2C4A, 0x17404A, 0x0A0F18, 0x0C1119]],
        [[0xC9D0DE, 0xDDD5CF, 0xCFD2DC, 0xC8D6D4, 0xDEDFE3, 0xE2E3E7], [0x2A3040, 0x35302F, 0x262A38, 0x1F3330, 0x0A0A0C, 0x0C0C0F]],
        [[0xCDB8FF, 0xFFC6D3, 0xFFDDBF, 0xAEEBD6, 0xF1EBFA, 0xF5EEF8], [0x4A2F9E, 0x8A2F78, 0x2A3F9A, 0x0F6A62, 0x0D0919, 0x100B1D]],
    ];

    /// <summary>What the user starts from: a palette of the app as it is.</summary>
    public CustomPalette Start(Palette from, string name) => new(name, from, Shipped(from, false, "Accent").Hex, from switch
    {
        Palette.Politecnico => -.8, Palette.Classica => -.15, Palette.Carta => .8, Palette.Nebbia => -.55, Palette.Nitido => -.05, _ => -.35,
    }, from);

    /// <summary>The keys of WinUI that a palette sets, as OVERRIDES in scripts/windows/gen-tokens.py.</summary>
    public static readonly (string Key, string Token)[] Controls =
    [
        ("AccentFillColorDefaultBrush", "Accent"), ("AccentFillColorSecondaryBrush", "AccentHover"), ("AccentFillColorTertiaryBrush", "AccentPressed"), ("TextOnAccentFillColorPrimaryBrush", "OnAccent"),
        ("TextFillColorPrimaryBrush", "Label"), ("TextFillColorSecondaryBrush", "Secondary"), ("TextFillColorTertiaryBrush", "Tertiary"),
        ("ControlFillColorDefaultBrush", "Control"), ("ControlFillColorSecondaryBrush", "ControlHover"), ("ControlFillColorTertiaryBrush", "ControlPressed"), ("ControlStrokeColorDefaultBrush", "ControlBorder"),
        ("DividerStrokeColorDefaultBrush", "Hairline"), ("SubtleFillColorSecondaryBrush", "Fill"), ("SubtleFillColorTertiaryBrush", "Fill2"),
        ("LayerFillColorDefaultBrush", "Layer"), ("CardBackgroundFillColorDefaultBrush", "Surface"), ("SolidBackgroundFillColorBaseBrush", "Mica"), ("ContentDialogTopOverlay", "LayerSolid"), ("ContentDialogBackground", "Mica"),
        ("SystemFillColorSuccessBrush", "Ok"), ("SystemFillColorCautionBrush", "Warn"), ("SystemFillColorCriticalBrush", "Bad"),
        ("SystemFillColorSuccessBackgroundBrush", "OkBackground"), ("SystemFillColorCautionBackgroundBrush", "WarnBackground"), ("SystemFillColorCriticalBackgroundBrush", "BadBackground"),
    ];

    private string[]? _accents;

    /// <summary>The colours to choose from: those of the palettes and two more, then two rows of the same hues. Only the editor needs them, and they need every palette.</summary>
    public IReadOnlyList<string> Accents => _accents ??=
    [
        .. Enum.GetValues<Palette>().Where(palette => palette != Palette.Custom).Select(palette => Rgb.From(shipped(palette, false, "Accent")).Hex), "#0B4F4A", "#4A1D4A",
        .. new[] { (L: .42, C: .12), (L: .5, C: .13) }.SelectMany(row => new[] { 295, 335, 20, 55, 100, 155, 200, 222 }.Select(hue => FromLch(row.L, row.C, hue).Hex)),
    ];

    /// <summary>#RRGGBB or RRGGBB, null for anything else.</summary>
    public static Rgb? Parse(string? hex) => hex?.Trim().TrimStart('#') is { Length: 6 } digits && uint.TryParse(digits, NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out uint rgb) ? Rgb.From(0xFF000000 | rgb) : null;

    /// <summary>The halos and the two ends of a background at an intensity; 0.5 is the palette's own.</summary>
    public static Rgb[] Wall(Palette palette, bool isDark, double intensity)
    {
        var colours = Walls[(int)palette][isDark ? 1 : 0].Select(rgb => Rgb.From(0xFF000000 | rgb)).ToArray();
        var middle = colours[4].Mix(colours[5], .5);
        double part = .2 + 1.6 * intensity;
        for (int i = 0; i < 4; i++) colours[i] = Clamped(middle.Mix(colours[i], part));
        return colours;
    }

    /// <summary>Every token of the palette, by name.</summary>
    public Dictionary<string, Rgb> Make(CustomPalette palette, bool isDark)
    {
        double chroma = Math.Abs(palette.Tone) * .03, hue = palette.Tone < 0 ? 258 : 68, glass = palette.Glass;
        var accent = Parse(palette.Accent)!.Value;
        var (_, accentC, accentH) = ToLch(accent);
        var all = new Dictionary<string, Rgb>();
        foreach (string state in new[] { "New", "Ok", "Warn", "Bad" })
            foreach (string part in new[] { "", "Ink", "Background" }) all[state + part] = Shipped(palette.From, isDark, state + part);
        all["Scrim"] = Shipped(palette.From, isDark, "Scrim");

        Rgb ink, tint, window, surface, menu, raised;
        if (isDark)
        {
            (ink, tint) = (FromLch(.97, chroma * .5, hue).Rounded, FromLch(.85, chroma * 2 + .004, hue));
            (window, surface, menu, raised) = (FromLch(.17, chroma * 2.2, hue), tint, FromLch(.27, chroma * 1.8, hue), tint);
            all["Accent"] = FromLch(.9, Math.Min(accentC * .4, .07), accentH).Rounded;
            all["OnAccent"] = FromLch(.2, Math.Min(accentC * .35, .05), accentH).Rounded;
        }
        else
        {
            (ink, tint) = (FromLch(.2, chroma * .9, hue).Rounded, FromLch(.4, chroma * 2.6 + .004, hue));
            (window, surface, menu, raised) = (FromLch(.965, chroma * 1.1, hue), FromLch(.995, chroma * .25, hue), FromLch(.972, chroma * .9, hue), FromLch(.99, chroma * .3, hue).Rounded);
            (all["Accent"], all["OnAccent"]) = (accent, White);
        }
        (all["AccentHover"], all["AccentPressed"]) = (all["Accent"].With(.9), all["Accent"].With(.8));
        (all["Label"], all["Secondary"], all["Tertiary"]) = isDark ? (ink.With(.93), ink.With(.68), ink.With(.46)) : (ink.With(.9), ink.With(.64), ink.With(.5));
        all["Hairline"] = tint.With(.11);
        (all["Fill"], all["Fill2"], all["Selection"], all["SelectionStrong"]) = isDark ? (tint.With(.055), tint.With(.095), tint.With(.095), tint.With(.14)) : (tint.With(.05), tint.With(.085), tint.With(.08), tint.With(.12));

        var mica = Mica(window, Walls[(int)palette.Wall][isDark ? 1 : 0], isDark, glass).Rounded;
        double layer = isDark ? .06 - .05 * glass : .72 - .28 * glass;
        var solid = surface.Over(layer, mica);
        (all["Mica"], all["Layer"], all["LayerSolid"]) = (mica, surface.With(layer), solid.Rounded);
        all["Surface"] = surface.With(isDark ? .07 - .04 * glass : .94 - .24 * glass);
        all["Surface2"] = isDark ? surface.Over(.055, solid).Rounded : raised;
        all["Field"] = surface.With(isDark ? .07 : .78);
        (all["Control"], all["ControlHover"], all["ControlPressed"]) = isDark ? (raised.With(.07), raised.With(.1), raised.With(.04)) : (raised.With(.72), raised.With(.9), raised.With(.55));
        (all["ControlBorder"], all["ControlBorderBottom"]) = isDark ? (White.With(.07), White.With(0)) : (ink.With(.06), ink.With(.2));
        var row = isDark ? surface : tint.Rounded;
        (all["RowHover"], all["RowSelected"]) = (row.Over(isDark ? .055 : .03, solid).Rounded, row.Over(isDark ? .085 : .065, solid).Rounded);
        (all["Acrylic"], all["AcrylicBorder"]) = (menu.With(.96 - (isDark ? .08 : .12) * glass), isDark ? White.With(.1) : ink.With(.09));
        Rgb first = Shipped(palette.Wall, isDark, "Tint1"), second = Shipped(palette.Wall, isDark, "Tint2");
        (all["MicaTintA"], all["MicaTintB"]) = isDark ? (first.With(.05 + .18 * glass), second.With(.035 + .12 * glass)) : (first.With(.06 + .24 * glass), second.With(.045 + .19 * glass));
        (all["Tint1"], all["Tint2"], all["Tint3"]) = (first, second, first.Mix(second, .5).Rounded);

        for (int i = 1; i <= 10; i++) all[$"Course{i:00}"] = Course(palette, isDark, i);
        foreach (var (name, colour) in Ramp(accent)) all[name] = colour;
        if (isDark) all["SystemAccentColorLight2"] = all["SystemAccentColorLight3"] = all["Accent"]; // what the controls and links of WinUI take, see gen-tokens.py
        return all;
    }

    /// <summary>Darkest first, as the names of Windows have it: the third is the accent itself, the fourth the system accent.</summary>
    public static (string Name, Rgb Colour)[] Ramp(Rgb accent)
    {
        var (l, c, h) = ToLch(accent);
        return
        [
            ("SystemAccentColorDark3", Step(-.34, .85)), ("SystemAccentColorDark2", Step(-.22, .92)), ("SystemAccentColorDark1", accent), ("SystemAccentColor", FromLch(Math.Clamp(l + .12, 0, .92), c, h).Rounded),
            ("SystemAccentColorLight1", Step(.07, 1)), ("SystemAccentColorLight2", Step(.19, .9)), ("SystemAccentColorLight3", Step(.3, .7)),
        ];
        Rgb Step(double lighter, double part) => FromLch(Math.Clamp(l + .12 + lighter, .05, .97), c * part, h).Rounded;
    }

    /// <summary>The hue and the lightness of the palette it starts from; in light, dark enough for white text.</summary>
    private Rgb Course(CustomPalette palette, bool isDark, int number)
    {
        var (l, c, h) = ToLch(Shipped(palette.From, isDark, $"Course{number:00}"));
        c *= .3 + 1.4 * palette.Saturation;
        var colour = FromLch(l, c, h);
        for (int i = 0; !isDark && i < 40 && Contrast(White, colour) < Least; i++) colour = FromLch(l -= .01, c, h);
        return colour.Rounded;
    }

    /// <summary>The worst contrast of a text on what is behind it, in light and in dark, with the brightest or the darkest background under the glass.</summary>
    public (double Ratio, Legibility Level) Read(CustomPalette palette, Dictionary<string, Rgb> light, Dictionary<string, Rgb> dark)
    {
        double worst = Math.Min(Worst(palette, light, false), Worst(palette, dark, true));
        return (worst, worst < Least ? Legibility.Careful : worst < 5 ? Legibility.Good : Legibility.Excellent);
    }

    private static double Worst(CustomPalette palette, Dictionary<string, Rgb> all, bool isDark)
    {
        Rgb solid = all["LayerSolid"], surface = all["Surface"].Over(solid), accent = all["Accent"];
        double worst = Math.Min(Text(solid), Text(surface));
        worst = Math.Min(worst, Math.Min(Contrast(all["OnAccent"], accent), Contrast(all["OnAccent"], accent.Over(.9, surface))));
        foreach (string state in new[] { "New", "Ok", "Warn", "Bad" }) worst = Math.Min(worst, Contrast(all[state + "Ink"], all[state + "Background"].Over(surface)));
        foreach (var halo in Wall(palette.Wall, isDark, palette.Intensity)[..4].Append(Average(palette, isDark))) worst = Math.Min(worst, Text(all["Acrylic"].Over(halo)));
        return Math.Min(worst, Text(all["Surface"].Over(all["Layer"].Over(all["MicaTintA"].Over(all["Mica"])))));

        double Text(Rgb below) => Math.Min(Contrast(all["Label"].Over(below), below), Contrast(all["Secondary"].Over(below), below));
    }

    private static Rgb Average(CustomPalette palette, bool isDark)
    {
        var wall = Walls[(int)palette.Wall][isDark ? 1 : 0];
        Rgb low = Rgb.From(wall[4]), middle = low.Mix(Rgb.From(wall[5]), .5);
        return Clamped(middle.Mix(Average(wall), .2 + 1.6 * palette.Intensity));
    }

    private static Rgb Average(uint[] wall)
    {
        var middle = Rgb.From(wall[4]).Mix(Rgb.From(wall[5]), .5);
        var halos = wall[..4].Select(Rgb.From).ToArray();
        return new(middle.R * .55 + .1125 * halos.Sum(halo => halo.R), middle.G * .55 + .1125 * halos.Sum(halo => halo.G), middle.B * .55 + .1125 * halos.Sum(halo => halo.B));
    }

    /// <summary>The colour of the window takes some of the background's, more of it with more glass.</summary>
    private static Rgb Mica(Rgb window, uint[] wall, bool isDark, double glass)
    {
        var mixed = window.Mix(Average(wall), .15 + .3 * glass);
        if (!isDark) return mixed;
        var (l, c, h) = ToLch(mixed);
        return FromLch(Math.Clamp(l, .225, .27), Math.Min(c, .035), h);
    }

    // ----- The colour of the buttons -----

    public AccentCheck Check(CustomPalette palette)
    {
        var accent = Parse(palette.Accent)!.Value;
        double ratio = OnButton(accent);
        return new(ratio, ratio < Least, Distance(accent, Shipped(palette.From, false, "New")) < .1);
    }

    /// <summary>The nearest colour with the same hue that has neither fault; another hue only when that is not enough.</summary>
    public string Fix(CustomPalette palette)
    {
        var accent = Parse(palette.Accent)!.Value;
        var blue = Shipped(palette.From, false, "New");
        var (l, c, h) = ToLch(accent);
        for (int i = 0; i < 80 && OnButton(accent) < Least; i++) accent = FromLch(l -= .01, c, h).Rounded; // as it is saved
        if (Distance(accent, blue) < .1)
        {
            l = Math.Min(l, ToLch(blue).L - .24);
            accent = FromLch(l, c, h);
            if (Distance(accent, blue) < .1) accent = FromLch(l, c, (h + 38) % 360);
        }
        return accent.Hex;
    }

    /// <summary>White text, also while the pointer is on the button.</summary>
    private static double OnButton(Rgb accent) => Math.Min(Contrast(White, accent), Contrast(White, accent.Over(.9, White)));

    // ----- Colour -----

    private Rgb Shipped(Palette palette, bool isDark, string token) => Rgb.From(shipped(palette, isDark, token));
    private static Rgb Clamped(Rgb colour) => new(Math.Clamp(colour.R, 0, 255), Math.Clamp(colour.G, 0, 255), Math.Clamp(colour.B, 0, 255));

    /// <summary>WCAG, from 1 to 21.</summary>
    private static double Contrast(Rgb first, Rgb second)
    {
        double a = Luminance(first), b = Luminance(second);
        return (Math.Max(a, b) + .05) / (Math.Min(a, b) + .05);
    }

    private static double Luminance(Rgb colour) => .2126 * Linear(colour.R) + .7152 * Linear(colour.G) + .0722 * Linear(colour.B);

    private static double Linear(double channel)
    {
        channel /= 255;
        return channel <= .04045 ? channel / 12.92 : Math.Pow((channel + .055) / 1.055, 2.4);
    }

    private static double Gamma(double value) => 255 * (value <= .0031308 ? 12.92 * value : 1.055 * Math.Pow(value, 1 / 2.4) - .055);

    private static (double L, double A, double B) ToLab(Rgb colour)
    {
        double r = Linear(colour.R), g = Linear(colour.G), b = Linear(colour.B);
        double l = Math.Cbrt(.4122214708 * r + .5363325363 * g + .0514459929 * b), m = Math.Cbrt(.2119034982 * r + .6806995451 * g + .1073969566 * b), s = Math.Cbrt(.0883024619 * r + .2817188376 * g + .6299787005 * b);
        return (.2104542553 * l + .793617785 * m - .0040720468 * s, 1.9779984951 * l - 2.428592205 * m + .4505937099 * s, .0259040371 * l + .7827717662 * m - .808675766 * s);
    }

    private static double Distance(Rgb first, Rgb second)
    {
        var (a, b) = (ToLab(first), ToLab(second));
        return Math.Sqrt(Math.Pow(a.L - b.L, 2) + Math.Pow(a.A - b.A, 2) + Math.Pow(a.B - b.B, 2));
    }

    private static (double L, double C, double H) ToLch(Rgb colour)
    {
        var (l, a, b) = ToLab(colour);
        return (l, Math.Sqrt(a * a + b * b), (Math.Atan2(b, a) * 180 / Math.PI + 360) % 360);
    }

    /// <summary>With less chroma where the screen has no such colour: the lightness and the hue stay.</summary>
    private static Rgb FromLch(double l, double c, double h)
    {
        double cos = Math.Cos(h * Math.PI / 180), sin = Math.Sin(h * Math.PI / 180);
        c = Math.Max(0, c);
        var colour = Light(c);
        if (!IsShown(colour))
        {
            double low = 0, high = c;
            for (int i = 0; i < 22; i++)
            {
                double half = (low + high) / 2;
                if (IsShown(Light(half))) low = half;
                else high = half;
            }
            colour = Light(low);
        }
        return new(Gamma(Math.Clamp(colour.R, 0, 1)), Gamma(Math.Clamp(colour.G, 0, 1)), Gamma(Math.Clamp(colour.B, 0, 1)));

        (double R, double G, double B) Light(double chroma)
        {
            double a = chroma * cos, b = chroma * sin;
            double x = Math.Pow(l + .3963377774 * a + .2158037573 * b, 3), y = Math.Pow(l - .1055613458 * a - .0638541728 * b, 3), z = Math.Pow(l - .0894841775 * a - 1.291485548 * b, 3);
            return (4.0767416621 * x - 3.3077115913 * y + .2309699292 * z, -1.2684380046 * x + 2.6097574011 * y - .3413193965 * z, -.0041960863 * x - .7034186147 * y + 1.707614701 * z);
        }

        static bool IsShown((double R, double G, double B) colour) => colour is { R: >= -.0005 and <= 1.0005, G: >= -.0005 and <= 1.0005, B: >= -.0005 and <= 1.0005 };
    }
}
