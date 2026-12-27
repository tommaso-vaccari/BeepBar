using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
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
    private static readonly SolidColorBrush Clear = new(Microsoft.UI.Colors.Transparent);
    private readonly ResourceDictionary _palette;

    /// <summary>Colours that stay the same on a coloured button in both themes, as on the boards.</summary>
    private readonly ResourceDictionary _light;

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
        _own = IsDark ? (ResourceDictionary)palette.ThemeDictionaries["Dark"] : _light;
        // The brushes of the application's dictionary and not copies: WinUI gives them the new system colours by itself.
        _palette = IsContrast ? (ResourceDictionary)Application.Current.Resources.MergedDictionaries[^1].ThemeDictionaries[Contrast.Dictionary(IsContrast, IsDark)] : _own;
    }

    /// <summary>Draws a screen again when its theme changes and when the contrast theme of Windows does.</summary>
    public static void Follow(FrameworkElement screen, Action draw)
    {
        int drawn = Contrast.Version;
        screen.ActualThemeChanged += (_, _) => draw();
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
            drawn = Contrast.Version;
            draw();
        }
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
            made.ThemeDictionaries[isDark ? "Dark" : "Light"] = half;
        }
        return made;
    }

    private static ResourceDictionary Load(Palette palette) => new() { Source = new Uri($"ms-appx:///Theme/Palette.{palette}.xaml") };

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

    /// <summary>What was drawn with one looks the same with the other.</summary>
    public bool HasColoursOf(Look other) => (_palette, _version) == (other._palette, other._version);

    public static CornerRadius Radius => (CornerRadius)Application.Current.Resources["BbRadiusOverlay"];
    public static CornerRadius SmallRadius => (CornerRadius)Application.Current.Resources["BbRadiusControl"];

    public SolidColorBrush Brush(string name) => (SolidColorBrush)_palette[$"Bb{name}Brush"];
    public SolidColorBrush Course(long hue) => Brush(CourseName(hue));
    /// <summary>A course colour dark enough for <see cref="OnFill"/> on it.</summary>
    public SolidColorBrush CourseFill(long hue) => IsContrast ? Course(hue) : Cover(hue);
    public SolidColorBrush OnFill => IsContrast ? Brush("LayerSolid") : (SolidColorBrush)_light["BbOnAccentBrush"];
    /// <summary>On the yellow of a warning, which stays bright in both themes.</summary>
    public SolidColorBrush OnWarn => IsContrast ? OnFill : (SolidColorBrush)_light["BbLabelBrush"];
    /// <summary>On a button that is itself in the colour of <see cref="OnFill"/>.</summary>
    public SolidColorBrush OnWhite => IsContrast ? Brush("Label") : OnWarn;
    /// <summary>The colours that a course is known by, also in a contrast theme. For pictures and to choose one: never for text, nor under it.</summary>
    public SolidColorBrush Picture(long hue) => (SolidColorBrush)_own[$"Bb{CourseName(hue)}Brush"];
    /// <inheritdoc cref="Picture"/>
    public SolidColorBrush Cover(long hue) => (SolidColorBrush)_light[$"Bb{CourseName(hue)}Brush"];
    /// <summary>The empty part of a bar or a ring. In a contrast theme every surface has one colour, and it would not be seen.</summary>
    private Brush Groove => IsContrast ? new SolidColorBrush(Brush("Label").Color) { Opacity = .35 } : Brush("Fill2");
    private static string CourseName(long hue) => $"Course{(hue % 10 + 10) % 10 + 1:00}";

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

    /// <param name="style">A text style of Tokens.xaml, without Bb and TextStyle.</param>
    public TextBlock Text(string text, string style, string ink = "Label") => new()
    {
        Text = text, Style = (Style)Application.Current.Resources[$"Bb{style}TextStyle"], Foreground = Brush(ink),
        TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center,
    };

    /// <summary>The course colour laid lightly on the surface, for a card of that course.</summary>
    public Brush Tint(long hue, double strength)
    {
        if (IsContrast) return Brush("LayerSolid");
        var (surface, color) = (Brush("LayerSolid").Color, Course(hue).Color);
        return Gradient(new(0, 0), new(1, 1), (0, Mix(surface, color, strength)), (1, Mix(surface, color, strength * .4)));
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

    /// <summary>The short name of a course in its colour.</summary>
    public Border CoursePill(string name, long hue)
    {
        var pill = Pill(name, IsContrast ? Brush("Fill") : new SolidColorBrush(Course(hue).Color) { Opacity = .15 }, Course(hue));
        pill.MinWidth = 52;
        return pill;
    }

    /// <summary>How many things are new, on the corner of a picture. Two digits make it wider.</summary>
    public Border CountBadge(long count)
    {
        var text = Text(count > 99 ? "99+" : $"{count}", "CaptionStrong");
        text.Foreground = OnFill;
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
        button.Resources["ButtonBackgroundPointerOver"] = over ?? Fade(fill, .88);
        button.Resources["ButtonBackgroundPressed"] = pressed ?? Fade(fill, .76);
        button.Resources["ButtonBackgroundDisabled"] = fill;
        button.Click += (_, _) => click();
        AutomationProperties.SetName(button, name);
        AutomationProperties.SetAutomationId(button, id);
        return button;
    }

    /// <summary>A button that looks like one: on a tinted card it needs its own surface and edge.</summary>
    public Button Raised(object content, string name, string id, Action click)
    {
        var button = Filled(content, name, id, Brush("Control"), click, Brush("ControlHover"), Brush("ControlPressed"));
        (button.BorderBrush, button.BorderThickness) = (Brush("ControlBorder"), new Thickness(1));
        return button;
    }

    /// <summary>A square button with an icon: the name is also its tooltip.</summary>
    public Button IconButton(string glyph, string name, string id, double size, Action click)
    {
        var button = Plain(Icon(glyph, 15, Brush("Label")), name, id, click);
        (button.Width, button.Height) = (size, size);
        ToolTipService.SetToolTip(button, name);
        return button;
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

    /// <summary>One bar per lesson, filled as far as it was watched. Three shapes however many lessons, as a row of elements would take longer to make than the rest of the panel.</summary>
    /// <param name="bars">Share watched and whether the lesson is new, oldest first.</param>
    /// <param name="widest">Few lessons leave the rest of the line empty.</param>
    public Canvas Histogram(IReadOnlyList<(double Watched, bool IsNew)> bars, Brush color, double height, double gap, double widest = double.PositiveInfinity)
    {
        var fresh = Brush("New");
        var (empty, watched, added) = (Shape(Groove), Shape(color), Shape(new SolidColorBrush(fresh.Color) { Opacity = IsDark ? .6 : .5 }));
        var canvas = new Canvas { Height = height, Children = { empty, watched, added } };
        canvas.SizeChanged += (_, size) =>
        {
            // Whole pixels: a bar is two or three of them, and a blurred edge would show.
            double scale = canvas.XamlRoot?.RasterizationScale ?? 1;
            double Snap(double value) => Math.Round(value * scale) / scale;
            var (emptyBars, watchedBars, addedBars) = (new GeometryGroup(), new GeometryGroup(), new GeometryGroup());
            double step = Math.Min((size.NewSize.Width + gap) / bars.Count, widest + gap);
            for (int i = 0; i < bars.Count; i++)
            {
                double left = Snap(i * step), right = Math.Max(left + 1 / scale, Snap((i + 1) * step - gap));
                var (share, isNew) = bars[i];
                double top = isNew ? 0 : Snap(height * (1 - Math.Clamp(share, 0, 1)));
                if (top > 0) emptyBars.Children.Add(new RectangleGeometry { Rect = new(left, 0, right - left, top) });
                if (top < height) (isNew ? addedBars : watchedBars).Children.Add(new RectangleGeometry { Rect = new(left, top, right - left, height - top) });
            }
            (empty.Data, watched.Data, added.Data) = (emptyBars, watchedBars, addedBars);
        };
        return canvas;

        static Path Shape(Brush fill) => new() { Fill = fill };
    }
}
