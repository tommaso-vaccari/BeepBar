using System.Globalization;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;

namespace BeepBar.App;

/// <summary>The user's own palette (#486), on a copy: nothing outside changes until it is saved.</summary>
internal sealed partial class PaletteEditor : UserControl
{
    private const double Wide = 860;
    private const int Across = 8;
    private readonly PaletteMaker _maker = Look.Maker;
    private readonly Func<string, string> _text;
    private readonly Look _look;
    private readonly PalettePreview _light, _dark;
    private readonly TextBlock _level, _ratio, _hex, _issueTitle, _issueText;
    private readonly ProgressBar _bar = new() { Maximum = 100, Margin = new Thickness(0, 6, 0, 0) };
    private readonly Border _sample, _dot, _issue;
    private readonly StackPanel _ramp = new() { Orientation = Orientation.Horizontal, Spacing = 2, VerticalAlignment = VerticalAlignment.Center }, _courses = new() { Orientation = Orientation.Horizontal, Spacing = 4 };
    private readonly GridView _accents, _walls;
    private readonly Slider _tone, _glass, _intensity, _saturation;
    private readonly TextBox _name;
    private readonly ComboBox _from;
    private readonly Button _save;
    /// <summary>The controls are being set, not used.</summary>
    private bool _isShowing;

    public CustomPalette Draft { get; private set; }

    /// <summary>The editor in the place of this one, after a change of theme.</summary>
    public PaletteEditor? Next { get; set; }

    /// <summary>The part that takes the keyboard when the editor opens.</summary>
    internal string Start { get; }

    /// <param name="focused">The control that gets the keyboard.</param>
    /// <param name="done">Gets the palette to save, null when nothing should change.</param>
    public PaletteEditor(CustomPalette start, Look look, Func<string, string> text, Action<CustomPalette?> done, string focused = "palette.name")
    {
        Start = focused;
        (Draft, _look, _text) = (start, look, text);
        (_light, _dark) = (new(false, text), new(true, text));
        var palettes = Enum.GetValues<Palette>().Where(palette => palette != Palette.Custom).ToArray();
        string[] names = [.. palettes.Select(palette => palette == Palette.Classica ? text("classic_c4f52c") : palette.ToString())];

        _name = new TextBox { MaxLength = CustomPalette.NameLength, PlaceholderText = text("PaletteName") };
        _name.TextChanged += (_, _) => Change(Draft with { Name = _name.Text });
        _from = new ComboBox { ItemsSource = names, HorizontalAlignment = HorizontalAlignment.Stretch };
        _from.SelectionChanged += (_, _) => { if (_from.SelectedIndex >= 0) Change(_maker.Start(palettes[_from.SelectedIndex], Draft.Name)); };
        Named(_name, "name_aa7f99", "palette.name");
        Named(_from, "start_from_8e7340", "palette.from");

        _accents = Choices("action_colour_2c347a", "palette.accent", _maker.Accents.Select(hex => (hex, (Brush)new SolidColorBrush(Colour(PaletteMaker.Parse(hex)!.Value)))), 28, 28, spreads: true, choose: index => Change(Draft with { Accent = _maker.Accents[index] }));
        _sample = new Border { Width = 14, Height = 14, CornerRadius = Look.SmallRadius, VerticalAlignment = VerticalAlignment.Center };
        _hex = look.Text("", "Caption", "Secondary");
        var pick = new Button { Content = text("PaletteShowColours") };
        AutomationProperties.SetAutomationId(pick, "palette.pick");
        pick.Click += async (_, _) => await PickAsync();
        (_issueTitle, _issueText) = (look.Text("", "BodyStrong"), look.Text("", "Caption"));
        _issueText.TextWrapping = TextWrapping.Wrap;
        AutomationProperties.SetLiveSetting(_issueText, AutomationLiveSetting.Polite);
        var fix = new Button { Content = text("fix_c7adee") };
        Named(fix, "fix_c7adee", "palette.fix");
        fix.Click += (_, _) => { Change(Draft with { Accent = _maker.Fix(Draft) }); _accents.Focus(FocusState.Programmatic); }; // the button goes away
        _issue = new Border
        {
            Child = Look.Row(12, Look.Icon("\uE7BA", 16, look.Brush("WarnInk")), new StackPanel { Children = { _issueTitle, _issueText } }, fix), Padding = new Thickness(12, 8, 8, 8), CornerRadius = Look.SmallRadius,
            Background = look.Brush("WarnBackground"), BorderBrush = look.Brush("Warn"), BorderThickness = new Thickness(3, 0, 0, 0),
        };

        _tone = Range("neutral_tone_dd4245", "palette.tone", -100, value => Draft with { Tone = value });
        _glass = Range("transparency_3b8898", "palette.glass", 0, value => Draft with { Glass = value });
        _intensity = Range("PaletteIntensity", "palette.intensity", 0, value => Draft with { Intensity = value });
        _saturation = Range("PaletteSaturation", "palette.saturation", 0, value => Draft with { Saturation = value });
        _walls = Choices("wallpaper_11e4ba", "palette.wall", palettes.Select((palette, i) =>
        {
            var wall = PaletteMaker.Wall(palette, false, .5);
            return (names[i], (Brush)Look.Gradient(new(0, 0), new(1, 1), (0, Colour(wall[0])), (.5, Colour(wall[4])), (1, Colour(wall[2]))));
        }), 58, 36, spreads: false, choose: index => Change(Draft with { Wall = palettes[index] }));

        var detail = look.Text(text("PaletteAccentDetail"), "Caption", "Secondary");
        detail.TextWrapping = TextWrapping.Wrap;
        var left = new StackPanel
        {
            Spacing = 6, Children =
            {
                Pair(Card("name_aa7f99", _name), Card("start_from_8e7340", _from)),
                Card("action_colour_2c347a", detail, _accents, Look.Row(10, pick, Look.Line(6, _sample, _hex), _ramp), _issue),
                Pair(Card("neutral_tone_dd4245", _tone, Ends("cool_fa4966", "neutral_9866d4", "warm_c17b64")), Card("transparency_3b8898", _glass, Ends("more_solid_506229", null, "more_glass_1650da"))),
                Card("wallpaper_11e4ba", _walls, Look.Row(12, look.Text(text("intensity_6695d7"), "Caption", "Secondary"), _intensity, null)),
                Card("course_colours_b538cd", Look.Row(12, Look.Line(16, look.Text(text("saturation_ee6a49"), "Caption", "Secondary"), look.Text(text("pastel_b21d9f"), "Caption", "Secondary")), _saturation, look.Text(text("vivid_db956a"), "Caption", "Secondary")), _courses),
            },
        };

        _dot = Look.Dot(8, look.Brush("Ok"));
        (_level, _ratio) = (look.Text("", "BodyStrong"), look.Text("", "Caption", "Secondary"));
        var reading = Card(Look.Row(8, Look.Line(12, look.Text(text("legibility_158113"), "Body"), Look.Line(6, _dot, _level)), new Border(), _ratio), _bar);
        AutomationProperties.SetAccessibilityView(_bar, AccessibilityView.Raw);
        var right = new StackPanel { Spacing = 8, Children = { reading, look.Text(text("light_ed9da6"), "Body"), _light, look.Text(text("dark_3854a6"), "Body"), _dark } };

        var both = new Grid { Padding = new Thickness(32, 6, 32, 16), ColumnSpacing = 24, RowSpacing = 16, ColumnDefinitions = { new(), new() }, RowDefinitions = { new() { Height = GridLength.Auto }, new() { Height = GridLength.Auto } }, Children = { left, right } };
        SizeChanged += (_, e) => Arrange(e.NewSize.Width >= Wide);
        Arrange(true);

        var back = new HyperlinkButton { Content = look.Text(text("appearance_7c05a2"), "PageTitle", "Secondary"), Padding = new Thickness(0) };
        Named(back, "appearance_7c05a2", "palette.back");
        back.Click += (_, _) => done(null);
        var here = look.Text(text("custom_f460a6"), "PageTitle");
        AutomationProperties.SetHeadingLevel(here, AutomationHeadingLevel.Level1);
        var head = Look.Line(12, back, Look.Icon("\uE76C", 14, look.Brush("Secondary")), here);
        head.Margin = new Thickness(32, 0, 32, 2);

        _save = new Button { Content = text("save_1e231f"), MinWidth = 106, Style = (Style)Application.Current.Resources["AccentButtonStyle"] };
        Named(_save, "save_1e231f", "palette.save");
        _save.Click += (_, _) => done(Draft with { Name = Draft.Name.Trim() is { Length: > 0 } name ? name : text("PaletteName") });
        var cancel = new Button { Content = text("cancel_60cfce"), MinWidth = 106 };
        Named(cancel, "cancel_60cfce", "palette.cancel");
        cancel.Click += (_, _) => done(null);
        var reset = new Button { Content = text("reset_e880b1") };
        Named(reset, "reset_e880b1", "palette.reset");
        reset.Click += (_, _) => Change(_maker.Start(Draft.From, Draft.Name));
        var bar = new Border { Child = Look.Row(8, Look.Line(8, _save, cancel), new Border(), reset), Padding = new Thickness(32, 14, 32, 14), BorderBrush = look.Brush("Hairline"), BorderThickness = new Thickness(0, 1, 0, 0) };

        var scroll = new ScrollViewer { Content = both, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        Grid.SetRow(scroll, 1);
        Grid.SetRow(bar, 2);
        Content = new Grid { RowDefinitions = { new() { Height = GridLength.Auto }, new(), new() { Height = GridLength.Auto } }, Children = { head, scroll, bar } };
        Loaded += (_, _) => (Look.Below(this).OfType<Control>().FirstOrDefault(control => AutomationProperties.GetAutomationId(control) == focused) ?? _name).Focus(FocusState.Programmatic);
        Show();

        void Arrange(bool isWide)
        {
            Grid.SetColumnSpan(left, isWide ? 1 : 2);
            Grid.SetColumnSpan(right, isWide ? 1 : 2);
            Grid.SetColumn(right, isWide ? 1 : 0);
            Grid.SetRow(right, isWide ? 0 : 1);
        }
    }

    private void Change(CustomPalette draft)
    {
        if (_isShowing || draft == Draft) return;
        Draft = draft;
        Show();
    }

    private void Show()
    {
        _isShowing = true;
        if (_name.Text != Draft.Name) _name.Text = Draft.Name;
        _from.SelectedIndex = (int)Draft.From;
        _accents.SelectedIndex = _maker.Accents.ToList().IndexOf(Draft.Accent);
        _walls.SelectedIndex = (int)Draft.Wall;
        (_tone.Value, _glass.Value, _intensity.Value, _saturation.Value) = (Draft.Tone * 100, Draft.Glass * 100, Draft.Intensity * 100, Draft.Saturation * 100);
        _isShowing = false;

        var (light, dark) = (_maker.Make(Draft, false), _maker.Make(Draft, true));
        _light.Show(light, PaletteMaker.Wall(Draft.Wall, false, Draft.Intensity));
        _dark.Show(dark, PaletteMaker.Wall(Draft.Wall, true, Draft.Intensity));
        var accent = PaletteMaker.Parse(Draft.Accent)!.Value;
        (_sample.Background, _hex.Text) = (new SolidColorBrush(Colour(accent)), Draft.Accent);
        Tiles(_ramp, PaletteMaker.Ramp(accent).Select(step => step.Colour), 16, 3, accent);
        Tiles(_courses, Enumerable.Range(1, 10).Select(i => light[$"Course{i:00}"]).Concat(Enumerable.Range(1, 10).Select(i => dark[$"Course{i:00}"])), 14, 7);

        var (ratio, level) = _maker.Read(Draft, light, dark);
        _level.Text = _text(level switch { Legibility.Excellent => "excellent_4d189f", Legibility.Good => "good_60363d", _ => "careful_a6ff4c" });
        _ratio.Text = string.Format(_text("PaletteMinimum"), Ratio(ratio));
        _dot.Background = _bar.Foreground = _look.Brush(level == Legibility.Careful ? "Bad" : level == Legibility.Good ? "Warn" : "Ok");
        _bar.Value = Math.Clamp((ratio - 3) / 4, .05, 1) * 100;

        var check = _maker.Check(Draft);
        _save.IsEnabled = !check.IsLow;
        _issue.Visibility = check.IsLow || check.IsNearNew ? Visibility.Visible : Visibility.Collapsed;
        if (_issue.Visibility == Visibility.Collapsed) { _issueText.Text = ""; return; } // the same words are news the next time
        string kind = check is { IsLow: true, IsNearNew: true } ? "PaletteBoth" : check.IsLow ? "PaletteLow" : "PaletteNear", words = string.Format(_text(kind + "Detail"), Ratio(Math.Floor(check.Ratio * 10) / 10), Ratio(4.5)); // 4.49 is not 4.5
        if (_issueText.Text == words) return;
        (_issueTitle.Text, _issueText.Text) = (_text(kind), words);
        AutomationProperties.SetName(_issueText, $"{_issueTitle.Text}. {words}");
        (FrameworkElementAutomationPeer.FromElement(_issueText) ?? FrameworkElementAutomationPeer.CreatePeerForElement(_issueText))?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
    }

    private static string Ratio(double ratio) => ratio.ToString("0.0", CultureInfo.CurrentCulture);

    /// <summary>For the board: the picker is fully open.</summary>
    internal Action<ContentDialog>? PickerOpened { get; set; }

    internal async Task PickAsync()
    {
        var accent = Colour(PaletteMaker.Parse(Draft.Accent)!.Value);
        var picker = new ColorPicker { Color = accent, PreviousColor = accent, IsAlphaEnabled = false, IsMoreButtonVisible = false, IsColorChannelTextInputVisible = false, ColorSpectrumComponents = ColorSpectrumComponents.SaturationValue };
        var scroll = new ScrollViewer { Content = picker, Padding = new(0, 0, 16, 0), Margin = new(0, 0, -16, 0) }; // the bar goes beside the picker, not over it
        var root = XamlRoot;
        Fit(root, null);
        root.Changed += Fit;
        var dialog = new ContentDialog { XamlRoot = root, RequestedTheme = ActualTheme, Title = _text("PaletteShowColours"), Content = scroll, PrimaryButtonText = "OK", CloseButtonText = _text("cancel_60cfce"), DefaultButton = ContentDialogButton.Primary };
        dialog.Opened += (_, _) => PickerOpened?.Invoke(dialog);
        try { if (await dialog.ShowAsync() != ContentDialogResult.Primary) return; }
        catch (System.Runtime.InteropServices.COMException error) { System.Diagnostics.Debug.WriteLine(error); return; } // another dialog is open
        finally { root.Changed -= Fit; }
        var editor = this;
        while (editor.Next is { } next) editor = next;
        editor.Change(editor.Draft with { Accent = new Rgb(picker.Color.R, picker.Color.G, picker.Color.B).Hex });

        // 220: the title and the buttons, which WinUI lets fall below the edge of a low window.
        void Fit(XamlRoot sender, XamlRootChangedEventArgs? e) => scroll.MaxHeight = Math.Max(120, sender.Size.Height - 220);
    }

    // ----- Parts -----

    internal static Color Colour(Rgb colour)
    {
        uint argb = colour.Argb;
        return Color.FromArgb((byte)(argb >> 24), (byte)(argb >> 16), (byte)(argb >> 8), (byte)argb);
    }

    private void Named(FrameworkElement control, string key, string id)
    {
        AutomationProperties.SetName(control, _text(key));
        AutomationProperties.SetAutomationId(control, id);
    }

    private Slider Range(string key, string id, double least, Func<double, CustomPalette> change)
    {
        var slider = new Slider { Minimum = least, Maximum = 100, StepFrequency = 1, SmallChange = 5 };
        (slider.Resources["SliderHorizontalHeight"], slider.Resources["SliderPreContentMargin"], slider.Resources["SliderPostContentMargin"]) = (22.0, 9.0, 9.0); // or the last card falls below the edge
        Named(slider, key, id);
        slider.ValueChanged += (_, e) => { if (!_isShowing) Change(change(e.NewValue / 100)); };
        return slider;
    }

    private GridView Choices(string key, string id, IEnumerable<(string Name, Brush Fill)> choices, double width, double height, bool spreads, Action<int> choose)
    {
        var grid = new GridView { SelectionMode = ListViewSelectionMode.Single, IsMultiSelectCheckBoxEnabled = false, ItemContainerTransitions = null, Margin = new Thickness(-2, -5, -2, -8) };
        ScrollViewer.SetVerticalScrollMode(grid, ScrollMode.Disabled); // the page scrolls
        foreach (var (name, fill) in choices)
        {
            var item = new GridViewItem { Content = new Border { Width = width, Height = height, CornerRadius = Look.SmallRadius, Background = fill }, MinWidth = 0, MinHeight = 0, Padding = new Thickness(3), Margin = new Thickness(1) };
            AutomationProperties.SetAutomationId(item, $"{id}[{grid.Items.Count}]");
            AutomationProperties.SetName(item, name);
            ToolTipService.SetToolTip(item, name);
            grid.Items.Add(item);
        }
        Named(grid, key, id);
        grid.Loaded += (_, _) => { Spread(); if (grid.ItemsPanelRoot is ItemsWrapGrid rows) rows.MaximumRowsOrColumns = Across; };
        if (spreads) grid.SizeChanged += (_, _) => Spread();
        grid.SelectionChanged += (_, _) => 
        {
            if (_isShowing) return;
            if (grid.SelectedIndex < 0) Show(); // Ctrl and a click take the selection away, and one is always in use
            else choose(grid.SelectedIndex);
        };
        return grid;

        // One row of the design, over the whole card.
        void Spread() { if (spreads && grid.ActualWidth > 0 && grid.ItemsPanelRoot is ItemsWrapGrid rows) rows.ItemWidth = Math.Floor(grid.ActualWidth / Across); }
    }

    private Border Card(string key, params UIElement[] parts) => Card(_look.Text(_text(key), "Body"), parts);

    private Border Card(FrameworkElement title, params UIElement[] parts)
    {
        var stack = new StackPanel { Spacing = 4, Children = { title } };
        foreach (var part in parts) stack.Children.Add(part);
        return new Border { Child = stack, Padding = new Thickness(12, 6, 12, 8), CornerRadius = Look.SmallRadius, Background = _look.Brush("Surface"), BorderBrush = _look.Brush("Hairline"), BorderThickness = new Thickness(1) };
    }

    private static Grid Pair(Border first, Border second)
    {
        Grid.SetColumn(second, 1);
        return new Grid { ColumnSpacing = 6, ColumnDefinitions = { new(), new() }, Children = { first, second } };
    }

    private Grid Ends(string first, string? middle, string last)
    {
        var grid = new Grid();
        foreach (var (key, side) in new[] { (first, HorizontalAlignment.Left), (middle, HorizontalAlignment.Center), (last, HorizontalAlignment.Right) })
        {
            if (key is null) continue;
            var words = _look.Text(_text(key), "Caption", "Secondary");
            words.HorizontalAlignment = side;
            grid.Children.Add(words);
        }
        return grid;
    }

    private void Tiles(StackPanel row, IEnumerable<Rgb> colours, double size, double radius, Rgb? chosen = null)
    {
        int i = 0;
        foreach (var colour in colours)
        {
            if (i == row.Children.Count) row.Children.Add(new Border { Width = size, Height = size, CornerRadius = new CornerRadius(radius), Background = new SolidColorBrush() });
            var tile = (Border)row.Children[i++];
            ((SolidColorBrush)tile.Background).Color = Colour(colour);
            (tile.BorderBrush, tile.BorderThickness) = (_look.Brush("Label"), new Thickness(chosen?.Hex == colour.Hex ? 1.5 : 0));
        }
    }
}
