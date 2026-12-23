using System.Globalization;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

/// <summary>The page «Novità» (#485): the files that wait for a choice, then what arrived, day by day.</summary>
internal sealed partial class NewsView : UserControl
{
    private const double Gap = 12;
    /// <summary>The Mac's NewsMetrics.minimumCardWidth: below it the options are hard to read.</summary>
    private const double MinimumCard = 240;
    /// <summary>A card costs about 1.5 ms, and a course that was emptied leaves one for each of its files: made as the user gets there.</summary>
    private const int Batch = 24;
    /// <summary>While the user scrolls: whole rows whatever the columns, in less than a frame.</summary>
    private const int NextBatch = 6;

    private sealed record Line(NewsLine Content, int Row);

    private readonly NewsSession _session;
    private readonly Func<string, string> _text;
    private readonly SelectorBar _tabs = new() { Padding = new Thickness(3), CornerRadius = Look.Radius, BorderThickness = new Thickness(1), HorizontalAlignment = HorizontalAlignment.Left };
    private readonly Dictionary<NewsTab, InfoBadge> _counts = [];
    private readonly ContentControl _lastSync = new() { IsTabStop = false, VerticalAlignment = VerticalAlignment.Center };
    private readonly DropDownButton _filter = new() { VerticalAlignment = VerticalAlignment.Center };
    private readonly InfoBar _problem = new() { Severity = InfoBarSeverity.Warning, IsClosable = false };
    private readonly Grid _cards = new() { ColumnSpacing = Gap, RowSpacing = Gap };
    private readonly Dictionary<string, (NewsCard Card, Border View)> _shownCards = [];
    private readonly ContentControl _note = new() { IsTabStop = false };
    private readonly Border _list = new() { CornerRadius = Look.Radius, BorderThickness = new Thickness(1), Padding = new Thickness(9, 3, 9, 9) };
    private readonly ItemsRepeater _lines = new() { Layout = new StackLayout { Spacing = 2 }, VerticalCacheLength = .5, TabFocusNavigation = KeyboardNavigationMode.Once, XYFocusKeyboardNavigation = XYFocusKeyboardNavigationMode.Enabled };
    private readonly ScrollViewer _scroll;
    private Look _look;
    private NewsPage? _page;
    private int _made = Batch;

    public NewsView(NewsSession session, Func<string, string> text)
    {
        (_session, _text, _look) = (session, text, Look.Of(this));
        foreach (var tab in Enum.GetValues<NewsTab>())
        {
            var count = _counts[tab] = new InfoBadge { Visibility = Visibility.Collapsed };
            var name = new TextBlock { Text = text(NewsBuilder.Key(tab)), Style = (Style)Application.Current.Resources["BbBodyTextStyle"], VerticalAlignment = VerticalAlignment.Center };
            var label = Look.Line(8, name, count);
            (label.Margin, label.MinHeight) = (new Thickness(12, 2, 12, 4), 20); // the control gives its padding only to its own text
            var item = new SelectorBarItem { Tag = tab, Child = label };
            AutomationProperties.SetName(item, name.Text);
            _tabs.Items.Add(item);
        }
        AutomationProperties.SetAutomationId(_tabs, "news.filter");
        AutomationProperties.SetName(_tabs, text("what_s_new_4e976d"));
        _tabs.SelectionChanged += (bar, _) => { if (bar.SelectedItem?.Tag is NewsTab tab && tab != _page?.Tab) _session.Show(tab); };

        AutomationProperties.SetAutomationId(_filter, "news.kind");
        var menu = new MenuFlyout { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.BottomEdgeAlignedRight };
        foreach (var filter in Enum.GetValues<NewsFilter>())
        {
            var item = new RadioMenuFlyoutItem { Text = text(NewsBuilder.Key(filter)), Tag = filter, GroupName = "NewsFilter" };
            item.Click += (_, _) => _session.SetFilter(filter);
            menu.Items.Add(item);
        }
        _filter.Flyout = menu;

        AutomationProperties.SetAutomationId(_list, "news.list");
        _lines.ItemTemplate = new LineFactory(this);
        _scroll = new ScrollViewer
        {
            Content = new StackPanel { Spacing = 16, Padding = new Thickness(20, 0, 20, 20), Children = { _problem, _cards, _note, _list } },
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
        };
        var header = Look.Row(Gap, _tabs, _lastSync, _filter);
        _lastSync.HorizontalAlignment = HorizontalAlignment.Right;
        header.Margin = new Thickness(20, 2, 20, 16);
        var page = new Grid { RowDefinitions = { new() { Height = GridLength.Auto }, new() }, Children = { header, _scroll } };
        Grid.SetRow(_scroll, 1);
        Content = page;

        _cards.SizeChanged += (_, _) => { Arrange(); MakeMore(); };
        _scroll.SizeChanged += (_, _) => MakeMore();
        _scroll.ViewChanged += (_, _) => MakeMore();
        header.SizeChanged += (_, e) => _lastSync.Visibility = e.NewSize.Width < 720 ? Visibility.Collapsed : Visibility.Visible; // the command bar has it too
        ActualThemeChanged += (_, _) => { if (_page is { } shown) Draw(shown, redraw: true); };
        // Not here: only a page that is in the window knows the window's theme, and would draw everything twice.
        Loaded += (_, _) => MakeMore();
        Loading += (_, _) => { if (_page is null) session.Open(content => Draw(content, redraw: false)); };
    }

    private void Draw(NewsPage page, bool redraw)
    {
        var focused = XamlRoot is null ? null : FocusManager.GetFocusedElement(XamlRoot) as UIElement;
        if (focused is null || !IsInside(focused, this)) { DrawPage(page, redraw); return; }
        var (state, card, row) = (focused.FocusState, _cards.Children.ToList().FindIndex(view => IsInside(focused, view)), (focused as FrameworkElement)?.Tag as NewsRow);
        DrawPage(page, redraw);
        UpdateLayout();
        if (IsInside(focused, this) || !_session.IsActive) return; // or the focus would bring the window with it
        // What had the focus is gone. The keyboard goes on from the same place, never on an option: the key may still be down.
        int line = row is null ? -1 : page.Lines.ToList().FindIndex(other => other is NewsRow same && same.Id == row.Id);
        var next = card >= 0 && _cards.Children.Count > 0 ? _cards.Children[Math.Min(card, _cards.Children.Count - 1)]
            : line >= 0 && _lines.TryGetElement(line) is ContentControl { Content: Button button } ? button : (UIElement)_tabs.SelectedItem;
        next.Focus(state == FocusState.Unfocused ? FocusState.Programmatic : state);
    }

    private static bool IsInside(DependencyObject? element, UIElement parent)
    {
        for (; element is not null; element = VisualTreeHelper.GetParent(element))
            if (ReferenceEquals(element, parent)) return true;
        return false;
    }

    private void DrawPage(NewsPage page, bool redraw)
    {
        redraw |= _page is null;
        var before = _page;
        _page = page;
        if (redraw)
        {
            _look = Look.Of(this);
            (_tabs.Background, _tabs.BorderBrush) = (_look.Brush("Fill2"), _look.Brush("Hairline"));
            _tabs.Resources["SelectorBarItemBackgroundSelected"] = _look.Brush("Surface2");
            (_list.Background, _list.BorderBrush) = (_look.Brush("Surface"), _look.Brush("Hairline"));
            _cards.Children.Clear();
            _shownCards.Clear();
        }
        var tab = _tabs.Items[(int)page.Tab];
        if (!ReferenceEquals(_tabs.SelectedItem, tab)) _tabs.SelectedItem = tab;
        Count(NewsTab.Lessons, page.Lessons);
        Count(NewsTab.Files, page.Files);
        Count(NewsTab.Resolve, page.ToResolve);
        if (redraw || before!.LastSync != page.LastSync) _lastSync.Content = _look.Text(page.LastSync, "Caption", "Secondary");
        _filter.Content = _text(NewsBuilder.Key(page.Filter));
        AutomationProperties.SetName(_filter, $"{_text("NewsFilter")}: {_filter.Content}");
        foreach (var item in ((MenuFlyout)_filter.Flyout).Items.OfType<RadioMenuFlyoutItem>()) item.IsChecked = item.Tag is NewsFilter filter && filter == page.Filter;

        (_problem.Message, _problem.IsOpen) = (page.Problem ?? "", page.Problem is not null);
        _problem.Visibility = page.Problem is null ? Visibility.Collapsed : Visibility.Visible; // or the page keeps its spacing
        if (before?.Tab != page.Tab) _made = Batch;
        DrawCards(page);
        if (redraw || before!.Note != page.Note) _note.Content = Wrapped(page.Note ?? "", "Caption", "Secondary");
        _note.Visibility = page.Note is null ? Visibility.Collapsed : Visibility.Visible;

        _list.Visibility = page.Lines.Count == 0 && page.Empty is null ? Visibility.Collapsed : Visibility.Visible;
        if (!redraw && before!.Lines.SequenceEqual(page.Lines) && before.Empty == page.Empty) return;
        if (page.Empty is { } empty)
        {
            _list.Child = Empty(empty);
            return;
        }
        int row = 0;
        _lines.ItemsSource = page.Lines.Select(line => new Line(line, line is NewsRow ? row++ : -1)).ToList();
        _list.Child = _lines;
        if (before is not null && before.Tab != page.Tab) _scroll.ChangeView(null, 0, null, disableAnimation: true);
    }

    private void Count(NewsTab tab, long count)
    {
        var (badge, item) = (_counts[tab], _tabs.Items[(int)tab]);
        (badge.Value, badge.Visibility) = ((int)count, count > 0 ? Visibility.Visible : Visibility.Collapsed);
        (badge.Background, badge.Foreground) = tab == NewsTab.Resolve ? (_look.Brush("Warn"), _look.OnWarn) : (_look.Brush("New"), _look.OnFill);
        AutomationProperties.SetItemStatus(item, count > 0 ? count.ToString(CultureInfo.CurrentCulture) : "");
    }

    // Cards. One that is still there stays the same control: rebuilding it would lose the focus and a click that is under way.

    /// <summary>The next cards, once their place is less than a screen away. They only move what is below them.</summary>
    private void MakeMore()
    {
        if (!IsLoaded || _page is not { } page || _made >= page.Cards.Count) return; // a last scroll event can come after the page has left
        if (_cards.TransformToVisual(_scroll).TransformPoint(new(0, _cards.ActualHeight)).Y > _scroll.ViewportHeight * 2) return;
        _made += NextBatch;
        DrawCards(page);
    }

    private void DrawCards(NewsPage page)
    {
        NewsCard[] cards = [.. page.Cards.Take(_made)];
        var wanted = cards.ToDictionary(card => card.Id);
        foreach (var (id, (card, view)) in _shownCards.ToArray())
        {
            if (wanted.TryGetValue(id, out var same) && same == card) continue;
            _cards.Children.Remove(view);
            _shownCards.Remove(id);
        }
        for (int i = 0; i < cards.Length; i++)
        {
            var card = cards[i];
            if (!_shownCards.TryGetValue(card.Id, out var shown)) shown = _shownCards[card.Id] = (card, Card(card));
            AutomationProperties.SetAutomationId(shown.View, $"news.card[{i}]");
            if (i < _cards.Children.Count && ReferenceEquals(_cards.Children[i], shown.View)) continue;
            int at = _cards.Children.IndexOf(shown.View);
            if (at >= 0) _cards.Children.RemoveAt(at);
            _cards.Children.Insert(i, shown.View);
        }
        foreach (var (_, view) in _shownCards.Values)
            foreach (var option in Options(view)) Look.Enable(option, !page.Locked);
        _cards.Visibility = cards.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        Arrange();
    }

    private static IEnumerable<Button> Options(Border card) => ((StackPanel)card.Child).Children.OfType<Button>();

    private void Arrange()
    {
        int columns = Math.Clamp((int)((_cards.ActualWidth + Gap) / (MinimumCard + Gap)), 1, 3), rows = (_cards.Children.Count + columns - 1) / columns;
        while (_cards.ColumnDefinitions.Count < columns) _cards.ColumnDefinitions.Add(new ColumnDefinition());
        while (_cards.ColumnDefinitions.Count > columns) _cards.ColumnDefinitions.RemoveAt(columns);
        while (_cards.RowDefinitions.Count < rows) _cards.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        while (_cards.RowDefinitions.Count > rows) _cards.RowDefinitions.RemoveAt(rows);
        for (int i = 0; i < _cards.Children.Count; i++)
        {
            Grid.SetColumn((Border)_cards.Children[i], i % columns);
            Grid.SetRow((Border)_cards.Children[i], i / columns);
        }
    }

    private Border Card(NewsCard card)
    {
        var place = Look.Row(6, card.Hue is { } hue ? Look.Dot(8, _look.Course(hue)) : null, _look.Text(card.Place, "Caption", "Secondary"), null);
        var content = new StackPanel
        {
            Children =
            {
                Look.Row(10, FileIcon.Of(_look, card.Name), new StackPanel { Children = { _look.Text(card.Name, "BodyStrong"), place } }, null),
                Wrapped(card.Message, "Body", "Secondary", new Thickness(0, 8, 0, 0)),
            },
        };
        if (card.Detected is { } detected) content.Children.Add(Wrapped(detected, "Caption", "Secondary", new Thickness(0, 2, 0, 0)));
        for (int i = 0; i < card.Options.Count; i++)
        {
            int index = i;
            var option = card.Options[i];
            // None stands out, unlike on the boards: for some files the first option moves a copy to the Recycle Bin (the owner's decision, #343).
            var button = _look.Raised(new StackPanel { Children = { Wrapped(option.Title, "Body", "Label"), Wrapped(option.Subtitle, "Caption", "Secondary") } },
                $"{option.Title}: {option.Subtitle}, {card.Name}", $"news.option[{i}]", () => _session.Resolve(card, index));
            (button.Padding, button.Margin) = (new Thickness(11, 9, 11, 9), new Thickness(0, i == 0 ? 10 : 6, 0, 0));
            (button.HorizontalAlignment, button.HorizontalContentAlignment) = (HorizontalAlignment.Stretch, HorizontalAlignment.Left);
            content.Children.Add(button);
        }
        var show = new MenuFlyoutItem { Text = _text("ShellShowInExplorer") };
        show.Click += (_, _) => _session.Reveal(card);
        var view = new Border
        {
            Child = content, Padding = new Thickness(15), CornerRadius = Look.Radius, Background = _look.Brush("Surface"), BorderBrush = _look.Brush("Hairline"),
            BorderThickness = new Thickness(1), IsTabStop = true, UseSystemFocusVisuals = true, ContextFlyout = new MenuFlyout { Items = { show } },
        };
        AutomationProperties.SetName(view, $"{card.Name}. {card.Message}");
        return view;
    }

    private TextBlock Wrapped(string text, string style, string ink, Thickness margin = default)
    {
        var block = _look.Text(text, style, ink);
        (block.TextWrapping, block.TextTrimming, block.Margin) = (TextWrapping.Wrap, TextTrimming.None, margin);
        return block;
    }

    // The list.

    /// <summary>Makes the lines that are on screen, however many there are.</summary>
    private sealed partial class LineFactory(NewsView view) : IElementFactory
    {
        // The repeater keeps an element that it gives back among its children, so each has to be used again.
        private readonly Stack<ContentControl> _free = [];

        public UIElement GetElement(ElementFactoryGetArgs args)
        {
            if (!_free.TryPop(out var place)) place = new ContentControl { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch };
            var line = (Line)args.Data;
            place.Content = line.Content is NewsDay day ? view.Day(day) : view.Row((NewsRow)line.Content, line.Row);
            return place;
        }

        public void RecycleElement(ElementFactoryRecycleArgs args)
        {
            var place = (ContentControl)args.Element;
            place.Content = null;
            _free.Push(place);
        }
    }

    private Grid Day(NewsDay day)
    {
        var title = _look.Text(day.Title, "CaptionStrong", "Secondary");
        AutomationProperties.SetHeadingLevel(title, Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel.Level2);
        var row = Look.Row(8, null, title, _look.Text(day.Count.ToString(CultureInfo.CurrentCulture), "CaptionStrong", "Secondary"));
        (row.Height, row.Padding) = (31, new Thickness(8, 0, 8, 0));
        return row;
    }

    private Button Row(NewsRow row, int index)
    {
        var (fill, ink) = row.Tone switch
        {
            NewsTone.New => ("NewBackground", "NewInk"),
            NewsTone.Warning => ("WarnBackground", "WarnInk"),
            _ => ("Fill2", "Secondary"),
        };
        var course = row.Course is null ? null : Pill(row.Course, new SolidColorBrush(_look.Course(row.Hue).Color) { Opacity = .15 }, _look.Course(row.Hue));
        if (course is not null) course.MinWidth = 52;
        var button = _look.Plain(
            Look.Row(Gap, Look.Line(Gap, row.IsLesson ? FileIcon.Recording(_look, row.Hue) : FileIcon.Of(_look, row.Title), course),
                new StackPanel { Children = { _look.Text(row.Title, "Body"), _look.Text(row.Detail, "Caption", "Secondary") } },
                Look.Line(Gap, Pill(row.Status, _look.Brush(fill), _look.Brush(ink)), _look.Text(row.Time, "Caption", "Secondary"))),
            string.Join(", ", new[] { row.CourseName, row.Title, row.Detail, row.Time }.Where(part => !string.IsNullOrEmpty(part))), $"news.list.row[{index}]", () => _session.OpenCourse(row));
        button.Tag = row;
        AutomationProperties.SetItemStatus(button, row.Status);
        AutomationProperties.SetHelpText(button, row.Opens ? _text("show_in_course_bb8231") : "");
        ToolTipService.SetToolTip(button, row.Detail.Length > 0 ? $"{row.Title}\n{row.Detail}" : row.Title);
        (button.Height, button.Padding, button.IsEnabled) = (48, new Thickness(8, 0, 8, 0), row.Opens);
        (button.HorizontalAlignment, button.HorizontalContentAlignment) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch);
        return button;
    }

    private Border Pill(string text, Brush fill, Brush ink)
    {
        var label = _look.Text(text, "CaptionStrong");
        (label.Foreground, label.HorizontalAlignment) = (ink, HorizontalAlignment.Center);
        return new Border { Child = label, Background = fill, CornerRadius = Look.SmallRadius, Padding = new Thickness(6, 2, 6, 2), VerticalAlignment = VerticalAlignment.Center };
    }

    private StackPanel Empty(NewsEmpty empty)
    {
        var panel = new StackPanel { Spacing = 8, Margin = new Thickness(0, 40, 0, 40), HorizontalAlignment = HorizontalAlignment.Center, Children = { Wrapped(empty.Title, "BodyStrongLarge", "Label") } };
        if (empty.Text.Length > 0) panel.Children.Add(Wrapped(empty.Text, "Body", "Secondary"));
        if (empty.ShowsAll)
        {
            var all = new Button { Content = _text("show_all_cc7eb3"), HorizontalAlignment = HorizontalAlignment.Center };
            all.Click += (_, _) => _session.ShowAll();
            panel.Children.Add(all);
        }
        foreach (var line in panel.Children.OfType<TextBlock>()) line.HorizontalTextAlignment = TextAlignment.Center;
        return panel;
    }
}
