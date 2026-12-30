using System.Globalization;
using System.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Windows.UI;
using Path = Microsoft.UI.Xaml.Shapes.Path;

namespace BeepBar.App;

/// <summary>
/// The design's colours and small parts for screens built in code, in one theme. Code gets no {ThemeResource}: a screen
/// asks for the Look of its ActualTheme and draws again when that changes: see <see cref="Follow"/>.
/// In a contrast theme (#850) every colour is a system one, and text and what is under it must be the two of one pair. So here
/// nothing is a mix, a fade or a wash of colours, and what a ground says elsewhere (a state, the pointer) an edge says.
/// </summary>
internal sealed class Look
{
    public static readonly SolidColorBrush Clear = new(Microsoft.UI.Colors.Transparent);
    private readonly ResourceDictionary _palette;

    /// <summary>Colours that stay the same on a coloured button in both themes, as on the boards.</summary>
    private readonly ResourceDictionary _light, _dark;

    /// <summary>The palette's own colours, which a contrast theme does not replace in pictures.</summary>
    private readonly ResourceDictionary _own;
    private readonly int _version = Contrast.Version;

    public bool IsDark { get; }
    public bool IsContrast { get; } = Contrast.IsOn;

    private Look(ElementTheme theme)
    {
        IsDark = theme == ElementTheme.Dark;
        var palette = Application.Current.Resources.MergedDictionaries.Last(dictionary =>
            dictionary.ThemeDictionaries.TryGetValue("Light", out object? light) && ((ResourceDictionary)light).ContainsKey("BbLabelBrush"));
        _light = (ResourceDictionary)palette.ThemeDictionaries["Light"];
        _dark = (ResourceDictionary)palette.ThemeDictionaries["Dark"];
        _own = IsDark ? _dark : _light;
        // The brushes of the application's dictionary and not copies: WinUI gives them the new system colours by itself.
        _palette = IsContrast ? (ResourceDictionary)Application.Current.Resources.MergedDictionaries[^1].ThemeDictionaries[Contrast.Dictionary(IsContrast, IsDark)] : _own;
    }

    /// <summary>Draws a screen again when its theme changes and when the contrast theme of Windows does.</summary>
    public static void Follow(FrameworkElement screen, Action draw)
    {
        int drawn = Contrast.Version;
        Look? last = null;
        // Not twice for one change: to have WinUI read the resources again the theme goes there and back, see Reread.
        screen.ActualThemeChanged += (_, _) =>
        {
            var look = Of(screen);
            if (last?.HasColoursOf(look) == true) return;
            last = look;
            draw();
        };
        // A contrast theme can leave ActualTheme as it is, so it has an event of its own. That one outlives the screen: only while
        // it is in the window, as for the text size in CourseView. An Unloaded can come after the next Loaded.
        screen.Loaded += (_, _) =>
        {
            Contrast.Changed -= Again;
            Contrast.Changed += Again;
            if (drawn != Contrast.Version) Again();
        };
        screen.Unloaded += (_, _) => { if (!screen.IsLoaded) Contrast.Changed -= Again; };

        void Again()
        {
            (drawn, last) = (Contrast.Version, Of(screen));
            draw();
            // What XAML itself took from the resources, such as the title of the page: once for a window, from its root.
            if (ReferenceEquals(screen.XamlRoot?.Content, screen)) Reread(screen);
        }
    }

    /// <summary>
    /// A contrast theme came or went. The dictionary goes on giving its own brushes after the theme is gone, so it is read
    /// again: before <see cref="Contrast.Read"/>, which has the screens drawn.
    /// </summary>
    public static void ReadContrastTheme()
    {
        var all = Application.Current.Resources.MergedDictionaries;
        all[^1] = new ResourceDictionary { Source = all[^1].Source };
    }

    private static Palette _used; // App.xaml has the default

    /// <summary>What is on screen keeps the colours it was drawn with until its theme changes.</summary>
    public static void Use(Palette palette, CustomPalette? custom = null)
    {
        if (palette == _used && custom == _custom) return;
        (_used, _custom) = (palette, custom);
        CourseArtwork.Clear();
        Application.Current.Resources.MergedDictionaries[^2] = palette == Palette.Custom ? Make(custom!) : Load(palette);
    }

    private static CustomPalette? _custom;
    private static readonly Dictionary<Palette, ResourceDictionary> Shipped = [];
    private static PaletteMaker? _maker;

    /// <summary>Reads the palettes it needs once, and only for who has a palette of their own.</summary>
    public static PaletteMaker Maker => _maker ??= new((palette, isDark, token) =>
    {
        if (!Shipped.TryGetValue(palette, out var colors)) Shipped[palette] = colors = Load(palette);
        var color = (Color)((ResourceDictionary)colors.ThemeDictionaries[isDark ? "Dark" : "Light"])[$"Bb{token}Color"];
        return (uint)(color.A << 24 | color.R << 16 | color.G << 8 | color.B);
    });

    /// <summary>The same keys as a Theme/Palette.*.xaml file.</summary>
    private static ResourceDictionary Make(CustomPalette custom)
    {
        var made = new ResourceDictionary();
        foreach (bool isDark in new[] { false, true })
        {
            var half = new ResourceDictionary();
            var all = Maker.Make(custom, isDark);
            foreach (var (token, value) in all)
            {
                var color = PaletteEditor.Colour(value);
                if (token.StartsWith("System", StringComparison.Ordinal)) { half[token] = color; continue; }
                (half[$"Bb{token}Color"], half[$"Bb{token}Brush"]) = (color, new SolidColorBrush(color));
            }
            foreach (var (key, token) in PaletteMaker.Controls) half[key] = new SolidColorBrush(PaletteEditor.Colour(all[token]));
            // The gradients of a Palette.*.xaml, see palette_dictionary in scripts/windows/gen-tokens.py.
            var accent = PaletteEditor.Colour(all["Accent"]);
            half["AccentButtonBackground"] = isDark ? Gradient(new(0, 0), new(0, 1), (0, accent), (1, Mix(Black, accent, .86))) : Gradient(new(0, 0), new(0, 1), (0, Mix(White, accent, .88)), (1, accent));
            foreach (string key in new[] { "ListViewItemBackgroundSelected", "ListViewItemBackgroundSelectedPointerOver", "ListViewItemBackgroundSelectedPressed", "MenuFlyoutItemBackgroundPointerOver" })
                half[key] = AccentWash(accent, isDark);
            made.ThemeDictionaries[isDark ? "Dark" : "Light"] = half;
        }
        return made;
    }

    private static ResourceDictionary Load(Palette palette) => new() { Source = new Uri($"ms-appx:///Theme/Palette.{palette}.xaml") };

    /// <summary>A question is open: the page behind it does nothing.</summary>
    internal static bool IsUnderDialog(XamlRoot root) => VisualTreeHelper.GetOpenPopupsForXamlRoot(root).Any(popup => popup.Child is ContentDialog);

    /// <summary>Everything drawn inside an element.</summary>
    internal static IEnumerable<DependencyObject> Below(DependencyObject parent)
    {
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(parent); i++)
        {
            var child = VisualTreeHelper.GetChild(parent, i);
            yield return child;
            foreach (var deeper in Below(child)) yield return deeper;
        }
    }

    /// <summary>A few colours of a palette that is not in use, for its picture in the settings.</summary>
    internal sealed class Swatches(Palette palette, CustomPalette? custom = null)
    {
        private readonly ResourceDictionary _colors = custom is null ? Load(palette) : Make(custom);
        public Swatch Light => new((ResourceDictionary)_colors.ThemeDictionaries["Light"]);
        public Swatch Dark => new((ResourceDictionary)_colors.ThemeDictionaries["Dark"]);
    }

    internal readonly struct Swatch(ResourceDictionary colors)
    {
        public Brush Mica => (Brush)colors["BbMicaBrush"];
        public Brush Layer => (Brush)colors["BbLayerSolidBrush"];
        public Brush Label => (Brush)colors["BbLabelBrush"];
        public Brush Line => (Brush)colors["BbTertiaryBrush"];
        public Brush Accent => (Brush)colors["BbAccentBrush"];
        public Brush Course(long hue) => (Brush)colors[$"Bb{CourseName(hue)}Brush"];
    }

    public static Look Of(FrameworkElement element) => new(element.ActualTheme);
    public static Look Of(ElementTheme theme) => new(theme);
    /// <summary>For what is over a video, in both themes.</summary>
    public static Look Dark => new(ElementTheme.Dark);

    /// <summary>In a contrast theme Windows makes Mica one colour, but it does not say which: the window gets the one its inks are for.</summary>
    public void CoverBackdrop(Grid window)
    {
        if (Contrast.Version > 0) window.Background = IsContrast ? Brush("Mica") : null; // 0: there was none since the start
    }

    /// <summary>The ground of the pages, from top to bottom.</summary>
    public (Color Top, Color Bottom) PageGround
    {
        get
        {
            if (IsContrast) return (Brush("Mica").Color, Brush("Mica").Color);
            var tokens = Application.Current.Resources.MergedDictionaries.First(dictionary =>
                dictionary.ThemeDictionaries.TryGetValue("Light", out object? light) && ((ResourceDictionary)light).ContainsKey("BbContentBrush"));
            var stops = ((LinearGradientBrush)((ResourceDictionary)tokens.ThemeDictionaries[IsDark ? "Dark" : "Light"])["BbContentBrush"]).GradientStops;
            return (stops[0].Color, stops[1].Color);
        }
    }

    /// <summary>What was drawn with one looks the same with the other.</summary>
    public bool HasColoursOf(Look other) => (_palette, _own, _version) == (other._palette, other._own, other._version); // the pictures keep the palette in a contrast theme (#914)

    public static CornerRadius Radius => (CornerRadius)Application.Current.Resources["BbRadiusOverlay"];
    public static CornerRadius SmallRadius => (CornerRadius)Application.Current.Resources["BbRadiusControl"];

    public SolidColorBrush Brush(string name) => (SolidColorBrush)_palette[$"Bb{name}Brush"];
    public SolidColorBrush Course(long hue) => Brush(CourseName(hue));
    /// <summary>A course colour dark enough for <see cref="OnFill"/> on it.</summary>
    public SolidColorBrush CourseFill(long hue) => IsContrast ? Course(hue) : Cover(hue);
    public SolidColorBrush OnFill => IsContrast ? Brush("LayerSolid") : (SolidColorBrush)_light["BbOnAccentBrush"];
    /// <summary>On a button that is itself in the colour of <see cref="OnFill"/>, over a picture, in both themes.</summary>
    public SolidColorBrush OnWhite => IsContrast ? Brush("Label") : (SolidColorBrush)_light["BbLabelBrush"];
    /// <summary>On the yellow of a warning, which stays bright in both themes.</summary>
    public SolidColorBrush OnWarn => IsContrast ? OnFill : Shared<SolidColorBrush>("WarnBadgeInkBrush");
    /// <summary>On the blue of what is new, which is too pale for white in the dark theme.</summary>
    public SolidColorBrush OnNew => IsDark && !IsContrast ? Shared<SolidColorBrush>("BadgeInkDarkBrush") : OnFill;
    /// <summary>For the words on a tinted ground, where the plain inks are too close to it (the last rules of the colour layer in win.css).</summary>
    public SolidColorBrush NewInk => IsDark && !IsContrast ? new(Mix(White, Brush("NewInk").Color, .72)) : Brush("NewInk");
    public SolidColorBrush OkInk => IsContrast ? Brush("OkInk") : new(IsDark ? Mix(White, Brush("OkInk").Color, .72) : Mix(Black, Brush("OkInk").Color, .82));
    /// <summary>The colours that a course is known by, also in a contrast theme. For pictures and to choose one: never for text, nor under it.</summary>
    public SolidColorBrush Picture(long hue) => (SolidColorBrush)_own[$"Bb{CourseName(hue)}Brush"];
    /// <inheritdoc cref="Picture"/>
    public SolidColorBrush Cover(long hue) => (SolidColorBrush)_light[$"Bb{CourseName(hue)}Brush"];
    /// <summary>The empty part of a bar or a ring. In a contrast theme every surface has one colour, and it would not be seen.</summary>
    private Brush Groove => IsContrast ? new SolidColorBrush(Brush("Label").Color) { Opacity = .35 } : Brush("Fill2");

    /// <summary>What the page is divided into: more solid than its ground, which still shows through (.pane in win.css).</summary>
    public SolidColorBrush Pane => IsContrast ? Brush("LayerSolid") : IsDark ? Shared<SolidColorBrush>("PaneDarkBrush") : new(Thin(Brush("Surface2").Color, .7));
    /// <summary>A card, or a row that stands on its own (.rc and .fr).</summary>
    public SolidColorBrush Card => IsDark && !IsContrast ? Shared<SolidColorBrush>("PaneDarkBrush") : Brush("Surface");

    private static Color White => Shared<Color>("FileTintWhite");
    private static Color Black => Shared<Color>("FileTintBlack");
    public static Color CoverShade => Shared<Color>("CoverShade");
    private static T Shared<T>(string name) => (T)Application.Current.Resources["Bb" + name];
    private static string CourseName(long hue) => $"Course{(hue % 10 + 10) % 10 + 1:00}";

    /// <summary>One step beyond Fill2, for a button held down: Classica has the same colour for Fill2 and SelectionStrong.</summary>
    public SolidColorBrush Held => new(Brush("Fill2").Color with { A = (byte)Math.Min(255, Brush("Fill2").Color.A * 3 / 2) });

    /// <summary>The colour with this much of it left, from 0 to 1.</summary>
    public static Color Fade(Color color, double strength) => color with { A = (byte)Math.Round(255 * strength) };

    /// <summary>The colour with this share of its own opacity.</summary>
    private static Color Thin(Color color, double share) => color with { A = (byte)Math.Round(color.A * share) };

    /// <summary>One colour laid over another, which may be translucent too.</summary>
    public static Color Over(Color top, Color under) => Weigh(top, top.A / 255.0, under, under.A / 255.0 * (1 - top.A / 255.0));

    /// <summary>color-mix() of CSS: this share of the first colour and the rest of the second, each weighed by its opacity.</summary>
    public static Color Blend(Color first, double share, Color second) => Weigh(first, first.A / 255.0 * share, second, second.A / 255.0 * (1 - share));

    private static Color Weigh(Color first, double a, Color second, double b)
    {
        double all = a + b;
        return all == 0 ? default : new Color { A = Byte(255 * all), R = Byte((first.R * a + second.R * b) / all), G = Byte((first.G * a + second.G * b) / all), B = Byte((first.B * a + second.B * b) / all) };

        static byte Byte(double value) => (byte)Math.Round(value);
    }

    public static Color Mix(Color surface, Color tint, double strength)
    {
        byte Channel(byte from, byte to) => (byte)Math.Round(from + (to - from) * strength);
        return new Color { A = surface.A, R = Channel(surface.R, tint.R), G = Channel(surface.G, tint.G), B = Channel(surface.B, tint.B) };
    }

    public static LinearGradientBrush Gradient(Point start, Point end, params (double Offset, Color Color)[] stops)
    {
        var gradient = new LinearGradientBrush { StartPoint = start, EndPoint = end };
        foreach (var (offset, color) in stops) gradient.GradientStops.Add(new GradientStop { Offset = offset, Color = color });
        return gradient;
    }

    /// <summary>What is chosen: the accent laid lightly, paler to the right (--acc-wash in win.css).</summary>
    private static LinearGradientBrush AccentWash(Color accent, bool isDark) => Gradient(new(0, 0), new(1, 0), (0, Fade(accent, isDark ? .20 : .11)), (1, Fade(accent, isDark ? .12 : .06)));

    /// <summary>The line around a card, with the light that falls on its top edge (--hl in win.css).</summary>
    public Brush Edge(Color line) => IsContrast ? Brush("Hairline") : FirstPixel(Over(line, Shared<Color>(IsDark ? "RimDarkColor" : "RimLightColor")), line);
    public Brush Edge() => Edge(Brush("Hairline").Color);

    /// <summary>One colour for the first pixel from the top and another for the rest, however high the element is.</summary>
    private static LinearGradientBrush FirstPixel(Color first, Color rest)
    {
        var brush = Gradient(new(0, 0), new(0, 1), (0, first), (1, first), (1, rest));
        brush.MappingMode = BrushMappingMode.Absolute;
        return brush;
    }

    /// <summary>Gives a card its ground, its edge and its shadow.</summary>
    public void Frame(Border card, Brush ground)
    {
        (card.Background, card.BorderBrush, card.BackgroundSizing) = (ground, Edge(), BackgroundSizing.OuterBorderEdge);
        Lift(card);
    }

    /// <summary>The initials on the accent, in a ring (.av). A contrast theme keeps the system's own.</summary>
    public void Portrait(PersonPicture face, Microsoft.UI.Xaml.Shapes.Ellipse ring)
    {
        string[] keys = ["PersonPictureEllipseFillThemeBrush", "PersonPictureForegroundThemeBrush"];
        ring.Fill = ring.Stroke = null;
        if (IsContrast)
        {
            if (face.Tag is null) return;
            foreach (string key in keys) face.Resources.Remove(key);
            face.Tag = null;
            Reread(face);
            return;
        }
        var (from, to) = ((Color)_palette["SystemAccentColor"], (Color)_palette["SystemAccentColorDark1"]);
        if (IsDark) (from, to) = (Mix(Black, from, .8), Mix(Black, to, .9));
        if (face.Tag is LinearGradientBrush known) (known.GradientStops[0].Color, known.GradientStops[1].Color) = (from, to); // as in Color(SelectorBar)
        else
        {
            (face.Tag, face.Resources[keys[1]]) = (face.Resources[keys[0]] = Gradient(new(.25, .07), new(.75, .93), (0, from), (1, to)), OnFill); // 150 degrees
            if (face.IsLoaded) Reread(face); // a contrast theme has gone
        }
        (ring.Fill, ring.Stroke, ring.StrokeThickness) = (Brush("Surface2"), new SolidColorBrush(Fade(Brush("Accent").Color, .24)), 1);
    }

    /// <summary>A control on screen looks for its resources again only when its theme changes.</summary>
    private static void Reread(FrameworkElement control)
    {
        var theme = control.RequestedTheme;
        control.RequestedTheme = control.ActualTheme == ElementTheme.Dark ? ElementTheme.Light : ElementTheme.Dark;
        control.RequestedTheme = theme;
    }

    /// <summary>The ground of the settings: the first colour of the window, gone after 260 (.setw).</summary>
    public LinearGradientBrush SettingsGround()
    {
        var solid = Brush("LayerSolid").Color;
        var brush = Gradient(new(0, 0), new(0, 260), (0, Blend(solid, IsDark ? .80 : .82, Brush("Tint1").Color)), (1, solid));
        brush.MappingMode = BrushMappingMode.Absolute;
        return brush;
    }

    /// <summary>The spaces of every page: around it, between its panes, and inside a pane from its line to the words, the same on both sides.</summary>
    public const double PageInset = 20, PaneGap = 16, PaneInset = 19;

    private static readonly ThemeShadow Shadow = new();

    /// <summary>The system's shadow of a card: Windows draws it once, and again only when the card changes.</summary>
    public static void Lift(UIElement card)
    {
        if (card.Shadow is not null) return;
        (card.Shadow, card.Translation) = (Shadow, new System.Numerics.Vector3(0, 0, 8));
    }

    /// <param name="style">A text style of Tokens.xaml, without Bb and TextStyle.</param>
    public TextBlock Text(string text, string style, string ink = "Label") => Text(text, style, Brush(ink));
    public TextBlock Text(string text, string style, Brush ink) => new()
    {
        Text = text, Style = (Style)Application.Current.Resources[$"Bb{style}TextStyle"], Foreground = ink,
        TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center,
    };

    /// <summary>The course colour laid lightly on a card of that course (.pcard in win.css), weaker in the dark theme.</summary>
    public Brush Tint(long hue, double strength, bool isOver = false)
    {
        if (IsContrast) return Brush("LayerSolid");
        var (ground, color) = (isOver ? Brush("Surface2").Color : Card.Color, CourseFill(hue).Color);
        if (IsDark) strength *= .7;
        return Gradient(new(0, 0), new(1, 1), (0, Over(Fade(color, strength), ground)), (1, Over(Fade(color, strength * .3), ground)));
    }

    /// <summary>The line around that card.</summary>
    public Brush TintEdge(long hue, double strength = .22) => TintEdge(CourseFill(hue).Color, strength);
    public Brush TintEdge(Color color, double strength) => IsContrast ? Brush("Hairline") : Edge(Blend(color, strength, Brush("Hairline").Color));

    /// <summary>The same on the panel, where a course has its two colours (--ta and --tb).</summary>
    public Brush Wash(long hue, string ground = "Fill")
    {
        if (IsContrast) return Brush("LayerSolid");
        var under = Brush(ground).Color;
        return Gradient(new(0, 0), new(1, 1), (0, Over(Fade(CourseFill(hue).Color, IsDark ? .17 : .085), under)), (1, Over(Fade(((SolidColorBrush)_dark[$"Bb{CourseName(hue)}Brush"]).Color, IsDark ? .04 : .035), under)));
    }

    /// <summary>An icon of the system's Fluent icon font.</summary>
    public static FontIcon Icon(string glyph, double size, Brush ink) => new() { Glyph = glyph, FontSize = size, Foreground = ink, IsTextScaleFactorEnabled = false };

    /// <summary>The font's check mark is too thin for a small badge.</summary>
    public static FrameworkElement Check(double size, Brush ink)
    {
        var line = new PathFigure { StartPoint = new(.1 * size, .55 * size) };
        line.Segments.Add(new LineSegment { Point = new(.38 * size, .82 * size) });
        line.Segments.Add(new LineSegment { Point = new(.9 * size, .22 * size) });
        return new Path
        {
            Data = new PathGeometry { Figures = { line } }, Width = size, Height = size, Stroke = ink, StrokeThickness = Math.Max(1.5, size / 7), VerticalAlignment = VerticalAlignment.Center,
            StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round, StrokeLineJoin = PenLineJoin.Round,
        };
    }

    /// <summary>A disc, with something in its middle.</summary>
    public static Border Dot(double size, Brush color, FrameworkElement? child = null)
    {
        if (child is not null) (child.HorizontalAlignment, child.VerticalAlignment) = (HorizontalAlignment.Center, VerticalAlignment.Center);
        return new() { Width = size, Height = size, CornerRadius = new CornerRadius(size / 2), Background = color, Child = child, VerticalAlignment = VerticalAlignment.Center };
    }

    /// <summary>A title over the items of a menu that follow, which is only read. The template of WinUI would cut a long one to leave room for the keys of the other items.</summary>
    public MenuFlyoutItem MenuTitle(string text) => new()
    {
        Text = text, IsEnabled = false, Foreground = Brush("Secondary"), FontSize = (double)Application.Current.Resources["BbTypeCaptionSize"], FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
        Template = _menuTitle ??= (ControlTemplate)XamlReader.Load("""
            <ControlTemplate TargetType="MenuFlyoutItem" xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
                <Grid Padding="12,8,12,6"><TextBlock Text="{TemplateBinding Text}" Foreground="{TemplateBinding Foreground}" FontSize="{TemplateBinding FontSize}" FontWeight="{TemplateBinding FontWeight}" TextTrimming="CharacterEllipsis" /></Grid>
            </ControlTemplate>
            """),
    };

    private static ControlTemplate? _menuTitle;

    /// <summary>A key as it looks on the keyboard.</summary>
    public Border KeyCap(string key) => new()
    {
        Child = Text(key, "CaptionStrong"), MinWidth = 24, Padding = new Thickness(6, 3, 6, 3), CornerRadius = SmallRadius,
        Background = Brush("Control"), BorderBrush = Brush("ControlBorder"), BorderThickness = new Thickness(1), VerticalAlignment = VerticalAlignment.Center,
    };

    /// <summary>A word on a coloured ground: a state, or the name of a course.</summary>
    public Border Pill(string text, Brush fill, Brush ink)
    {
        var label = Text(text, "CaptionStrong");
        (label.Foreground, label.HorizontalAlignment) = (ink, HorizontalAlignment.Center);
        return new Border { Child = label, Background = fill, CornerRadius = SmallRadius, Padding = new Thickness(6, 2, 6, 2), VerticalAlignment = VerticalAlignment.Center };
    }

    /// <summary>The ground of a course's short name and the words on it, as on the Mac (CoursePalette.badgeFill and badgeInk).</summary>
    public SolidColorBrush CourseBadge(long hue) => IsContrast ? Brush("Fill") : new(Fade(CourseFill(hue).Color, IsDark ? .30 : .13));
    public SolidColorBrush CourseInk(long hue) => IsDark || IsContrast ? Course(hue) : new(Mix(Black, Course(hue).Color, .78));

    /// <summary>The short name of a course in its colour.</summary>
    public Border CoursePill(string name, long hue)
    {
        var pill = Pill(name, CourseBadge(hue), CourseInk(hue));
        return AsCourse(pill);
    }

    /// <summary>As wide for five letters as for two, so that the titles in a list are one under the other.</summary>
    public static Border AsCourse(Border pill)
    {
        (pill.MinWidth, pill.MaxWidth) = (58, 120);
        return pill;
    }

    /// <summary>How many things are new, on the corner of a picture. Two digits make it wider.</summary>
    public Border CountBadge(long count)
    {
        var text = Text(count > 99 ? "99+" : $"{count}", "CaptionStrong");
        text.Foreground = OnNew;
        var badge = Dot(20, Brush("New"), text);
        (badge.Width, badge.MinWidth, badge.Padding) = (double.NaN, 20, new Thickness(3, 0, 3, 0));
        (badge.BorderBrush, badge.BorderThickness) = (Brush("LayerSolid"), new Thickness(1.5));
        (badge.HorizontalAlignment, badge.VerticalAlignment, badge.Margin) = (HorizontalAlignment.Right, VerticalAlignment.Top, new Thickness(0, -6, -6, 0));
        return badge;
    }

    /// <summary>Words in <see cref="OnFill"/> over a picture get a solid ground in a contrast theme: a shade is not enough there.</summary>
    public void Plate(StackPanel words)
    {
        if (IsContrast) (words.Background, words.Padding, words.CornerRadius) = (Brush("Label"), new Thickness(6, 4, 6, 4), SmallRadius);
    }

    public static StackPanel Line(double spacing, params UIElement?[] parts)
    {
        var line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = spacing, VerticalAlignment = VerticalAlignment.Center };
        foreach (var part in parts) if (part is not null) line.Children.Add(part);
        return line;
    }

    /// <summary>One line where only <paramref name="middle"/> gives way when there is not enough room.</summary>
    public static Grid Row(double spacing, FrameworkElement? leading, FrameworkElement middle, FrameworkElement? trailing)
    {
        var row = new Grid { ColumnSpacing = spacing };
        Add(leading, GridLength.Auto);
        Add(middle, new GridLength(1, GridUnitType.Star));
        Add(trailing, GridLength.Auto);
        return row;

        void Add(FrameworkElement? part, GridLength width)
        {
            if (part is null) return;
            Grid.SetColumn(part, row.ColumnDefinitions.Count);
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = width });
            part.VerticalAlignment = VerticalAlignment.Center;
            row.Children.Add(part);
        }
    }

    /// <summary>A button that is only its content until the pointer is on it.</summary>
    public Button Plain(object content, string name, string id, Action click) => Filled(content, name, id, Clear, click, Brush("RowHover"), Brush("RowSelected"));

    /// <summary>A button with its own colour, which the WinUI style would replace with grey under the pointer.</summary>
    public static Button Filled(object content, string name, string id, Brush fill, Action click, Brush? over = null, Brush? pressed = null)
    {
        var button = new Button
        {
            Content = content, Background = fill, BorderThickness = new Thickness(0), Padding = new Thickness(0), MinWidth = 0, MinHeight = 0,
            CornerRadius = SmallRadius, HorizontalContentAlignment = HorizontalAlignment.Center, VerticalContentAlignment = VerticalAlignment.Center,
        };
        if (Contrast.IsOn)
        {
            // The content has its own inks, made for this fill: not WinUI's Highlight, and nothing faded.
            (over, pressed) = (fill, fill);
            var edge = Of(ElementTheme.Light).Brush("Accent");
            (button.BorderBrush, button.BorderThickness) = (Clear, new Thickness(1));
            button.Resources["ButtonBorderBrushPointerOver"] = button.Resources["ButtonBorderBrushPressed"] = edge;
        }
        // WinUI fades between the two and mixes their colours too: the usual transparent is a white one, and the button would flash.
        if (fill is SolidColorBrush { Color.A: 0 } && over is SolidColorBrush { Color: { A: > 0 } hover }) button.Background = fill = new SolidColorBrush(Fade(hover, 0));
        button.Resources["ButtonBackgroundPointerOver"] = over ?? Fade(fill, .88);
        button.Resources["ButtonBackgroundPressed"] = pressed ?? Fade(fill, .76);
        button.Resources["ButtonBackgroundDisabled"] = fill;
        button.Click += (_, _) => click();
        AutomationProperties.SetName(button, name);
        AutomationProperties.SetAutomationId(button, id);
        return button;
    }

    /// <summary>A button that looks like one: on a tinted card it needs its own surface and edge.</summary>
    public Button Raised(object content, string name, string id, Action click, Brush? fill = null)
    {
        var button = Filled(content, name, id, fill ?? Brush("Control"), click, Brush("ControlHover"), Brush("ControlPressed"));
        (button.BorderBrush, button.BorderThickness, button.BackgroundSizing) = (ControlEdge(), new Thickness(1), BackgroundSizing.OuterBorderEdge);
        return button;
    }

    /// <summary>The line of a button, darker at the bottom in the light theme (--ctl-b and --ctl-bb), as WinUI draws its own.</summary>
    private Brush ControlEdge()
    {
        if (IsContrast) return Brush("ControlBorder");
        var line = Brush("ControlBorder").Color;
        var brush = FirstPixel(Over(line, Brush("ControlBorderBottom").Color), line);
        brush.RelativeTransform = new ScaleTransform { ScaleY = -1, CenterY = .5 };
        return brush;
    }

    /// <summary>A square button with an icon: the name is also its tooltip.</summary>
    public Button IconButton(string glyph, string name, string id, double size, Action click)
    {
        var button = Plain(Icon(glyph, 15, Brush("Label")), name, id, click);
        (button.Width, button.Height) = (size, size);
        ToolTipService.SetToolTip(button, name);
        return button;
    }

    /// <summary>The boards' segmented control: a SelectorBar in a track. <see cref="Color"/> paints it.</summary>
    public static SelectorBar Segments() => new() { Padding = new Thickness(3), CornerRadius = Radius, BorderThickness = new Thickness(1), HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Center };

    public static SelectorBarItem Segment(string name, object? tag = null, FrameworkElement? badge = null)
    {
        var label = Line(8, new TextBlock { Text = name, Style = (Style)Application.Current.Resources["BbBodyTextStyle"], VerticalAlignment = VerticalAlignment.Center }, badge);
        (label.Margin, label.MinHeight) = (new Thickness(12, 3, 12, 3), 20); // the control gives its padding only to its own text
        var item = new SelectorBarItem { Tag = tag, Child = label };
        AutomationProperties.SetName(item, name);
        return item;
    }

    public void Color(SelectorBar segments)
    {
        (segments.Background, segments.BorderBrush) = (Brush("Fill2"), Brush("Hairline"));
        var raised = IsDark && !IsContrast ? Fade(White, .14) : Brush("Surface2").Color;
        // A control that is on screen has already read its resources: the brush stays, in Tag, and changes its colour.
        // Resources.TryGetValue would also find the ones of WinUI, which every control shares.
        if (segments.Tag is SolidColorBrush known) known.Color = raised;
        else
        {
            var brush = new SolidColorBrush(raised);
            segments.Tag = brush;
            foreach (string state in new[] { "", "PointerOver", "Pressed" }) segments.Resources["SelectorBarItemBackgroundSelected" + state] = brush;
        }
    }

    public static void Round(Button button, double size) => (button.Width, button.Height, button.CornerRadius) = (size, size, new CornerRadius(size / 2));

    /// <summary>The content has its own colours, so the disabled ones of WinUI would not show.</summary>
    public static void Enable(Button button, bool enabled) => (button.IsEnabled, button.Opacity) = (enabled, enabled ? 1 : Contrast.IsOn ? .6 : .4);

    private static Brush Fade(Brush fill, double opacity) => fill is SolidColorBrush solid ? new SolidColorBrush(solid.Color) { Opacity = solid.Opacity * opacity } : fill;

    /// <summary>
    /// A thin bar with round ends. WinUI draws a radius over half the height as a point, not as a semicircle, and a
    /// parent's rounded clip has jagged edges: the fill lies over the background instead of inside it.
    /// </summary>
    public Grid Track(double fraction, Brush color, double height)
    {
        fraction = Math.Clamp(fraction, 0, 1);
        var round = new CornerRadius(height / 2);
        var track = new Grid { Height = height };
        track.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(fraction, GridUnitType.Star), MinWidth = fraction > 0 ? height : 0 });
        track.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1 - fraction, GridUnitType.Star) });
        var background = new Border { Background = Groove, CornerRadius = round };
        Grid.SetColumnSpan(background, 2);
        track.Children.Add(background);
        if (fraction > 0) track.Children.Add(new Border { Background = color, CornerRadius = round });
        return track;
    }

    /// <summary>A share of a disc, clockwise from the top.</summary>
    public Grid Pie(double fraction, Brush color, double size)
    {
        fraction = Math.Clamp(fraction, 0, 1);
        var pie = new Grid { Width = size, Height = size };
        pie.Children.Add(Dot(size, fraction >= 1 ? color : Groove));
        if (fraction is > 0 and < 1)
        {
            double r = size / 2, angle = 2 * Math.PI * fraction;
            var slice = new PathFigure { StartPoint = new(r, r), IsClosed = true };
            slice.Segments.Add(new LineSegment { Point = new(r, 0) });
            slice.Segments.Add(new ArcSegment
            {
                Point = new(r + r * Math.Sin(angle), r - r * Math.Cos(angle)), Size = new(r, r),
                IsLargeArc = fraction > .5, SweepDirection = SweepDirection.Clockwise,
            });
            pie.Children.Add(new Path { Data = new PathGeometry { Figures = { slice } }, Fill = color });
        }
        return pie;
    }

    /// <summary>A share of a ring, clockwise from the top, around <paramref name="child"/>.</summary>
    public Grid Ring(double fraction, Brush color, double size, double width, FrameworkElement child)
    {
        fraction = Math.Clamp(fraction, 0, 1);
        var ring = new Grid { Width = size, Height = size, VerticalAlignment = VerticalAlignment.Center };
        ring.Children.Add(new Microsoft.UI.Xaml.Shapes.Ellipse { Stroke = fraction >= 1 ? color : Groove, StrokeThickness = width });
        if (fraction is > 0 and < 1)
        {
            double middle = size / 2, r = middle - width / 2, angle = 2 * Math.PI * fraction;
            var arc = new PathFigure { StartPoint = new(middle, width / 2) };
            arc.Segments.Add(new ArcSegment
            {
                Point = new(middle + r * Math.Sin(angle), middle - r * Math.Cos(angle)), Size = new(r, r),
                IsLargeArc = fraction > .5, SweepDirection = SweepDirection.Clockwise,
            });
            ring.Children.Add(new Path { Data = new PathGeometry { Figures = { arc } }, Stroke = color, StrokeThickness = width, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round });
        }
        (child.HorizontalAlignment, child.VerticalAlignment) = (HorizontalAlignment.Center, VerticalAlignment.Center);
        ring.Children.Add(child);
        return ring;
    }

    /// <summary>One bar per lesson with round corners, filled as far as it was watched. Three shapes however many lessons, as a row of elements would take longer to make than the rest of the panel.</summary>
    /// <param name="bars">Share watched and whether the lesson is new, oldest first.</param>
    /// <param name="outlined">A new lesson has a blue edge, as on the cards; without, the bar itself is blue.</param>
    /// <param name="widest">Few lessons leave the rest of the line empty.</param>
    public Canvas Histogram(IReadOnlyList<(double Watched, bool IsNew)> bars, Brush color, double height, double gap, double widest = double.PositiveInfinity, bool outlined = false)
    {
        const double Edge = 1.5;
        var fresh = Brush("New");
        var (empty, watched, added) = (Shape(Groove), Shape(color), outlined ? new Path { Stroke = fresh, StrokeThickness = Edge } : Shape(new SolidColorBrush(fresh.Color) { Opacity = .5 }));
        var canvas = new Canvas { Height = height, Children = { empty, watched, added } };
        canvas.SizeChanged += (_, size) =>
        {
            // Whole pixels: a bar is two or three of them, and a blurred edge would show.
            double scale = canvas.XamlRoot?.RasterizationScale ?? 1;
            double Snap(double value) => Math.Round(value * scale) / scale;
            var (emptyBars, watchedBars, addedBars) = (new StringBuilder(), new StringBuilder(), new StringBuilder());
            double step = Math.Min((size.NewSize.Width + gap) / bars.Count, widest + gap);
            for (int i = 0; i < bars.Count; i++)
            {
                double left = Snap(i * step), right = Math.Max(left + 1 / scale, Snap((i + 1) * step - gap));
                var (share, isNew) = bars[i];
                double top = isNew && !outlined ? height : Snap(height * (1 - Math.Clamp(share, 0, 1)));
                if (top > 0 && !(isNew && !outlined)) Bar(emptyBars, left, 0, right, height, 0);
                if (top < height) Bar(watchedBars, left, top, right, height, 0);
                if (isNew) Bar(addedBars, left, 0, right, height, outlined ? Edge / 2 : 0);
            }
            (empty.Data, watched.Data, added.Data) = (Read(emptyBars), Read(watchedBars), Read(addedBars));
        };
        return canvas;

        static Path Shape(Brush fill) => new() { Fill = fill };

        // One string for all the bars: an object for every corner would cost more than the rest of the card.
        static void Bar(StringBuilder all, double left, double top, double right, double bottom, double inset)
        {
            (left, top, right, bottom) = (left + inset, top + inset, right - inset, bottom - inset);
            if (right <= left || bottom <= top) return;
            double r = Math.Min(2 - inset, Math.Min(right - left, bottom - top) / 2);
            all.Append(CultureInfo.InvariantCulture, $"M{left + r:0.##},{top:0.##}H{right - r:0.##}A{r:0.##},{r:0.##},0,0,1,{right:0.##},{top + r:0.##}V{bottom - r:0.##}A{r:0.##},{r:0.##},0,0,1,{right - r:0.##},{bottom:0.##}H{left + r:0.##}A{r:0.##},{r:0.##},0,0,1,{left:0.##},{bottom - r:0.##}V{top + r:0.##}A{r:0.##},{r:0.##},0,0,1,{left + r:0.##},{top:0.##}Z");
        }

        static Geometry? Read(StringBuilder bars) => bars.Length == 0 ? null : (Geometry)XamlBindingHelper.ConvertValue(typeof(Geometry), bars.ToString());
    }
}
