using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

/// <summary>The course pane of Home in its four layouts: the same card, with other parts and in another shape.</summary>
internal sealed partial class HomeView
{
    private const double HeroCover = 168, HeroHeight = 241, StripCover = 104, StripCard = 204, NarrowestStrip = 220, NarrowestTile = 176;

    /// <summary>The cards, which <see cref="FitCourses"/> gives their size.</summary>
    private readonly List<FrameworkElement> _cards = [];
    private Grid? _tiles;

    private void DrawCourses(HomePage page)
    {
        _cards.Clear();
        _tiles = null;
        _courses.Scroll.HorizontalScrollBarVisibility = _layout == HomeLayout.Strip ? ScrollBarVisibility.Auto : ScrollBarVisibility.Disabled;
        if (page.CoursesEmpty is { } empty)
        {
            _courses.Scroll.Content = new StackPanel { Padding = new Thickness(9, 0, 9, 9), Children = { Note(empty) } };
            return;
        }
        for (int i = 0; i < page.Cards.Count; i++) _cards.Add(Card(page.Cards[i], i));
        if (_layout is HomeLayout.Strip or HomeLayout.Grid)
        {
            _tiles = new Grid { ColumnSpacing = _layout == HomeLayout.Strip ? 10 : 8, RowSpacing = 8, Padding = _layout == HomeLayout.Strip ? new Thickness(11, 1, 11, 11) : new Thickness(7, 1, 7, 7) };
            foreach (var card in _cards) _tiles.Children.Add(card);
            _courses.Scroll.Content = _tiles;
            return;
        }
        var list = new StackPanel { Spacing = _layout == HomeLayout.Rows ? 6 : 8, Padding = new Thickness(13, 0, 13, 13) };
        if (_layout == HomeLayout.Rows && page.Hero is { } hero) list.Children.Add(Hero(hero));
        foreach (var card in _cards) list.Children.Add(card);
        _courses.Scroll.Content = list;
    }

    /// <summary>The cards share the height of the pane, as far as they stay readable; past that the pane scrolls.</summary>
    private void FitCourses()
    {
        double width = _courses.Scroll.ActualWidth, height = double.IsNaN(_page.Height) ? 0 : _courses.Scroll.ActualHeight;
        if (_cards.Count == 0 || width == 0) return;
        switch (_layout)
        {
            case HomeLayout.Column:
                foreach (var card in _cards) card.Height = Math.Clamp((height - 13 - 8 * (_cards.Count - 1)) / _cards.Count, 143 * _scale, 176 * _scale);
                break;
            case HomeLayout.Rows:
                foreach (var card in _cards) card.Height = 72 * _scale;
                break;
            case HomeLayout.Strip:
                double strip = Math.Max(NarrowestStrip, (width - 22 - 10 * (_cards.Count - 1)) / _cards.Count);
                foreach (var card in _cards) (card.Width, card.Height) = (strip, StripCover + (StripCard - StripCover) * _scale);
                Tiles(_cards.Count, GridLength.Auto);
                break;
            case HomeLayout.Grid:
                int columns = Math.Clamp((int)((width - 14 + 8) / (NarrowestTile + 8)), 1, _cards.Count == 1 ? 1 : 4), rows = (_cards.Count + columns - 1) / columns;
                foreach (var card in _cards) card.Height = Math.Clamp((height - 8 - 8 * (rows - 1)) / rows, 214 * _scale, 296 * _scale);
                Tiles(columns, new GridLength(1, GridUnitType.Star));
                break;
        }
    }

    private void Tiles(int columns, GridLength width)
    {
        var grid = _tiles!;
        int rows = (_cards.Count + columns - 1) / columns;
        if (grid.ColumnDefinitions.Count == columns && grid.RowDefinitions.Count == rows) return;
        grid.ColumnDefinitions.Clear();
        grid.RowDefinitions.Clear();
        for (int i = 0; i < columns; i++) grid.ColumnDefinitions.Add(new ColumnDefinition { Width = width });
        for (int i = 0; i < rows; i++) grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        for (int i = 0; i < _cards.Count; i++)
        {
            Grid.SetColumn(_cards[i], i % columns);
            Grid.SetRow(_cards[i], i / columns);
        }
    }

    /// <summary>The whole card opens the course; what does something else lies on top of it. The other parts let the click through.</summary>
    private Grid Card(HomeCard card, int index)
    {
        var open = Tinted(card.Hue, Said(card.Name, card.Meta, card.New, card.StatusText, card.ProgressLabel, card.Files, card.PendingNote, card.LastFile), $"home.course.open[{index}]", () => _session.OpenCourse(card.Id));
        AutomationProperties.SetHelpText(open, _text("open_the_course_in_beepbar_37023a"));
        open.Tag = $"open {card.Id}";
        var content = _layout switch
        {
            HomeLayout.Strip => StripContent(card, index),
            HomeLayout.Rows => RowContent(card, index),
            HomeLayout.Grid => TileContent(card, index),
            _ => ColumnContent(card, index),
        };
        var view = new Grid { Children = { open, content } };
        AutomationProperties.SetAutomationId(view, $"home.course[{index}]");
        return view;
    }

    private Button Tinted(long hue, string name, string id, Action click)
    {
        var button = Stretch(Look.Filled("", name, id, _look.Tint(hue, .17), click, _look.Tint(hue, .24), _look.Tint(hue, .32)));
        (button.VerticalAlignment, button.CornerRadius, button.BorderThickness) = (VerticalAlignment.Stretch, Look.Radius, new Thickness(1));
        button.BorderBrush = new SolidColorBrush(Look.Mix(_look.Brush("LayerSolid").Color, _look.Course(hue).Color, .3));
        button.Resources["ButtonBorderBrushPointerOver"] = button.Resources["ButtonBorderBrushPressed"] = button.BorderBrush;
        return button;
    }

    private Grid ColumnContent(HomeCard card, int index)
    {
        var header = Look.Row(12, Cover(card.Hue, 44),
            new StackPanel { VerticalAlignment = VerticalAlignment.Center, Children = { _look.Text(card.Title, "BodyStrongLarge"), _look.Text(card.Meta, "Caption", "Secondary") } },
            Look.Line(12, New(card), Chevron()));
        var state = Look.Line(8, Status(card), Files(card));
        FrameworkElement middle = card.Histogram.Count > 0 ? Look.Row(10, null, _look.Histogram(card.Histogram, _look.Course(card.Hue), 20, 2), state)
            : Look.Row(10, null, _look.Text(card.PendingNote ?? card.LastFile ?? "", "Caption", "Secondary"), state);
        // A narrow card keeps its lessons and gives up the words, which the card says to a screen reader anyway.
        middle.SizeChanged += (_, e) => state.Visibility = e.NewSize.Width < 250 ? Visibility.Collapsed : Visibility.Visible;
        return Rows(card, index, header, middle, new Thickness(12, 12, 12, 11), 34);
    }

    private Grid StripContent(HomeCard card, int index)
    {
        var cover = new Grid { Height = StripCover, Children = { Cover(card.Hue) } };
        if (New(card, onCover: true) is { } fresh) cover.Children.Add(fresh);
        if (Ring(card, 40) is { } ring)
        {
            var disc = Look.Dot(46, _look.Brush("LayerSolid"), ring);
            (disc.HorizontalAlignment, disc.VerticalAlignment, disc.Margin) = (HorizontalAlignment.Right, VerticalAlignment.Top, new Thickness(8));
            cover.Children.Add(disc);
        }
        var words = new StackPanel
        {
            Margin = new Thickness(6, 0, 6, 0), VerticalAlignment = VerticalAlignment.Center,
            Children = { _look.Text(card.Title, "BodyStrong"), Look.Row(8, Status(card), _look.Text(card.PendingNote ?? card.ToWatch, "Caption", "Secondary"), null) },
        };
        return Rows(card, index, cover, words, new Thickness(6), 32);
    }

    /// <summary>Two parts to look at and, at the bottom, what can be done.</summary>
    private Grid Rows(HomeCard card, int index, FrameworkElement top, FrameworkElement middle, Thickness padding, double height)
    {
        var grid = new Grid { Padding = padding, RowDefinitions = { new() { Height = GridLength.Auto }, new(), new() { Height = GridLength.Auto } }, Children = { top, middle, Actions(card, index, height) } };
        Grid.SetRow(middle, 1);
        Grid.SetRow((FrameworkElement)grid.Children[2], 2);
        middle.VerticalAlignment = VerticalAlignment.Center;
        top.IsHitTestVisible = middle.IsHitTestVisible = false;
        return grid;
    }

    private Grid RowContent(HomeCard card, int index)
    {
        var cover = new Grid { Children = { Cover(card.Hue, 40) }, VerticalAlignment = VerticalAlignment.Center };
        if (card.Unseen > 0) cover.Children.Add(_look.CountBadge(card.Unseen));
        var graph = card.Histogram.Count > 0 ? _look.Histogram(card.Histogram, _look.Course(card.Hue), 12, 1) : null;
        if (graph is not null) graph.Width = 80;
        var state = new StackPanel { Spacing = 6, VerticalAlignment = VerticalAlignment.Center, Children = { (UIElement?)Status(card) ?? new Border() } };
        if (graph is not null) state.Children.Add(graph);
        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Children = { _look.Text(card.Title, "BodyStrong"), _look.Text(card.PendingNote ?? (card.IsDone ? card.Meta : card.ToWatch), "Caption", "Secondary") } };
        var look = Look.Row(10, cover, words, state);
        look.IsHitTestVisible = false;
        look.SizeChanged += (_, e) => state.Visibility = e.NewSize.Width < 230 ? Visibility.Collapsed : Visibility.Visible;
        var row = Look.Row(8, null, look, card.Next is { } next ? Play(card, next, index, 32, withTitle: false, withAmount: false) : null);
        row.Padding = new Thickness(9, 0, 7, 0);
        return row;
    }

    private Grid TileContent(HomeCard card, int index)
    {
        var cover = new Grid { Children = { Cover(card.Hue) } };
        if (New(card, onCover: true) is { } fresh) cover.Children.Add(fresh);
        foreach (var part in cover.Children) part.IsHitTestVisible = false;
        if (card.Next is { } next)
        {
            var play = RoundPlay(card.Hue, 40, next.Label, $"home.course.play[{index}]", () => _session.Play(card));
            (play.Tag, play.HorizontalAlignment, play.VerticalAlignment, play.Margin) = ($"play {card.Id}", HorizontalAlignment.Right, VerticalAlignment.Bottom, new Thickness(8));
            cover.Children.Add(play);
        }
        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        if ((card.PendingNote ?? card.ToWatch) is { Length: > 0 } left) words.Children.Add(_look.Text(left, "Caption", "Secondary"));
        if (Status(card) is { } status) words.Children.Add(status);
        var bottom = new StackPanel { Spacing = 8, Margin = new Thickness(6, 8, 6, 4), Children = { _look.Text(card.Title, "BodyStrong"), Look.Row(10, Ring(card, 42), words, null) } };
        bottom.IsHitTestVisible = false;
        var tile = new Grid { Padding = new Thickness(6), RowDefinitions = { new(), new() { Height = GridLength.Auto } }, Children = { cover, bottom } };
        Grid.SetRow(bottom, 1);
        return tile;
    }

    private Button Hero(HomeHero hero)
    {
        var ground = new SolidColorBrush(_look.Brush("LayerSolid").Color) { Opacity = .85 };
        var tag = new Border
        {
            Child = Look.Line(8, _look.Text(hero.Verb, "CaptionStrong"), _look.Text(hero.Lesson, "Caption", "Secondary")), Background = ground, CornerRadius = Look.SmallRadius,
            Padding = new Thickness(9, 3, 9, 3), Margin = new Thickness(12), HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top,
        };
        var play = Look.Dot(46, _look.CourseFill(hero.Hue), Look.Icon("\uF5B0", 14, _look.OnFill));
        (play.BorderBrush, play.BorderThickness) = (new SolidColorBrush(_look.OnFill.Color) { Opacity = .25 }, new Thickness(1));
        (play.HorizontalAlignment, play.VerticalAlignment, play.Margin) = (HorizontalAlignment.Right, VerticalAlignment.Bottom, new Thickness(12));
        var amount = _look.Text(hero.Amount, "Caption", "Secondary");
        var words = new StackPanel
        {
            Spacing = 6, Margin = new Thickness(9, 8, 9, 0), Children = { _look.Text(hero.Title, "BodyStrong"), hero.Progress > 0 ? Look.Row(10, null, _look.Track(hero.Progress, _look.Course(hero.Hue), 4), amount) : amount },
        };
        var button = Tinted(hero.Hue, Said(hero.Label, hero.Lesson, hero.Amount), "home.hero", () => _session.OpenCourse(hero.CourseId));
        button.Content = new StackPanel { Children = { new Grid { Height = HeroCover, Children = { Cover(hero.Hue), tag, play } }, words } };
        (button.MinHeight, button.Padding, button.Margin, button.VerticalContentAlignment) = (HeroHeight, new Thickness(5), new Thickness(0, 1, 0, 9), VerticalAlignment.Top);
        return button;
    }

    // ----- Parts of a card -----

    private Border Cover(long hue, double size = double.NaN) => new() { Width = size, Height = size, CornerRadius = Look.Radius, Background = _look.CourseFill(hue) };

    private Border? New(HomeCard card, bool onCover = false)
    {
        if (card.New.Length == 0) return null;
        if (!onCover)
            return new Border
            {
                Background = _look.Brush("NewBackground"), CornerRadius = Look.SmallRadius, Padding = new Thickness(6, 1, 7, 1), VerticalAlignment = VerticalAlignment.Center,
                Child = Look.Line(4, Look.Dot(6, _look.Brush("New")), _look.Text(card.New, "CaptionStrong", "NewInk")),
            };
        var pill = _look.Pill(card.New, _look.Brush("New"), _look.OnFill);
        (pill.HorizontalAlignment, pill.VerticalAlignment, pill.Margin, pill.Padding) = (HorizontalAlignment.Left, VerticalAlignment.Top, new Thickness(8), new Thickness(8, 2, 8, 2));
        return pill;
    }

    private StackPanel? Status(HomeCard card) =>
        card.StatusText is { } status ? Look.Line(6, Look.Dot(7, _look.Brush(TrayPanel.Tone(card.Status))), _look.Text(status, "CaptionStrong", "Secondary")) : null;

    private Border? Files(HomeCard card) => card.Files.Length == 0 ? null : new Border
    {
        Background = _look.Brush("Surface2"), BorderBrush = _look.Brush("Hairline"), BorderThickness = new Thickness(1), CornerRadius = Look.SmallRadius, Padding = new Thickness(7, 1, 7, 1),
        Child = Look.Line(4, Look.Icon("\uE7C3", 10, _look.Brush("Label")), _look.Text(card.Files, "CaptionStrong")),
    };

    private Grid? Ring(HomeCard card, double size)
    {
        if (card.ProgressLabel.Length == 0) return null;
        var count = _look.Text($"{card.Done}/{card.Total}", "CaptionStrong");
        count.IsTextScaleFactorEnabled = false; // it is inside a ring of fixed size, and the card says it
        return _look.Ring((double)card.Done / Math.Max(1, card.Total), _look.Course(card.Hue), size, 4,
            new Viewbox { Child = count, MaxWidth = size - 12, StretchDirection = StretchDirection.DownOnly });
    }

    private FrameworkElement Actions(HomeCard card, int index, double height)
    {
        if (card.Next is not { } next)
        {
            var summary = _look.Text(card.Summary ?? "", "CaptionStrong", card.IsDone ? "OkInk" : "Secondary");
            var line = Look.Row(6, card.IsDone ? Look.Check(11, _look.Brush("OkInk")) : null, summary, null);
            (line.MinHeight, line.Margin, line.IsHitTestVisible) = (height, new Thickness(4, 0, 4, 0), false);
            return line;
        }
        Button? mark = null;
        if (card.CanMark)
        {
            // Until the engine can mark a lesson for this app (#488) the click opens the course, as in the panel.
            mark = Look.Filled(Look.Line(7, Look.Check(11, _look.Brush("OkInk")), _look.Text(_text("in_class_ebe6a9"), "BodyStrong", "OkInk")), $"{card.MarkLabel}, {card.Name}", $"home.course.attendance[{index}]",
                _look.Brush("OkBackground"), () => _session.OpenCourse(card.Id));
            (mark.Tag, mark.Height, mark.Padding) = ($"mark {card.Id}", height * _scale, new Thickness(11, 0, 11, 0));
            ToolTipService.SetToolTip(mark, card.MarkLabel);
        }
        return Look.Row(6, null, Play(card, next, index, height, withTitle: _layout == HomeLayout.Column, withAmount: true), mark);
    }

    private Button Play(HomeCard card, HomeNext next, int index, double height, bool withTitle, bool withAmount)
    {
        var dot = Look.Dot(height - 6, _look.CourseFill(card.Hue), Look.Icon("\uF5B0", 9, _look.OnFill));
        var amount = withAmount && next.Amount.Length > 0 ? _look.Text(next.Amount, "Caption", "Secondary") : null;
        var row = Look.Row(8, dot, _look.Text(withTitle || next.NeedsSignIn ? next.Title : next.Verb, withTitle ? "BodyStrong" : "CaptionStrong"), amount);
        // The title goes on for a few letters more where there is no room for both.
        if (amount is not null) row.SizeChanged += (_, e) => amount.Visibility = e.NewSize.Width < 110 ? Visibility.Collapsed : Visibility.Visible;
        var button = Stretch(_look.Raised(row, $"{next.Label}, {card.Name}", $"home.course.play[{index}]", () => _session.Play(card)));
        (button.Tag, button.Height, button.Padding) = ($"play {card.Id}", height * _scale, new Thickness(3, 0, 9, 0));
        ToolTipService.SetToolTip(button, next.Label);
        return button;
    }

    private Button RoundPlay(long hue, double size, string name, string id, Action click)
    {
        var button = Look.Filled(Look.Icon("\uF5B0", 12, _look.OnFill), name, id, _look.CourseFill(hue), click);
        Look.Round(button, size);
        (button.BorderBrush, button.BorderThickness) = (new SolidColorBrush(_look.OnFill.Color) { Opacity = .25 }, new Thickness(1));
        button.Resources["ButtonBorderBrushPointerOver"] = button.Resources["ButtonBorderBrushPressed"] = button.BorderBrush;
        ToolTipService.SetToolTip(button, name);
        return button;
    }
}
