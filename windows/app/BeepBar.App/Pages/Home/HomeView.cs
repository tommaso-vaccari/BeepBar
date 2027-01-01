using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

/// <summary>The page «Home» (#481): the courses in one of four layouts (HomeView.Courses.cs and the files after the layouts), what is left to watch and the new files.</summary>
internal sealed partial class HomeView : UserControl
{
    private const double Gap = 12, HeaderHeight = 54, RowHeight = 48;
    /// <summary>Below it the panes are one under the other and the page scrolls.</summary>
    private const double SideBySide = 720;
    /// <summary>Below it the panes would show less than two rows.</summary>
    private const double Shortest = 480;

    private static readonly TimeSpan Entrance = TimeSpan.FromMilliseconds(280);

    private sealed class Pane
    {
        public readonly TextBlock Title = new(), Note = new();
        public readonly ContentControl Trailing = new() { IsTabStop = false, VerticalAlignment = VerticalAlignment.Center };
        public readonly ScrollViewer Scroll = new() { HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        /// <summary>Under what scrolls.</summary>
        public readonly Border Bottom = new();
        public readonly Border Root;
        private readonly FrameworkElement _header;

        /// <summary>What is around the rows, with the lines of the pane.</summary>
        public double Around => _header.ActualHeight + Scroll.Margin.Top + Scroll.Margin.Bottom + 2;

        /// <param name="index">Its place on the boards.</param>
        public Pane(int index)
        {
            Title.Style = (Style)Application.Current.Resources["BbSubtitleTextStyle"];
            Note.Style = (Style)Application.Current.Resources["BbCaptionTextStyle"];
            Note.TextTrimming = TextTrimming.CharacterEllipsis;
            AutomationProperties.SetHeadingLevel(Title, AutomationHeadingLevel.Level2);
            var header = Look.Row(10, Title, Note, Trailing);
            (header.MinHeight, header.Padding) = (HeaderHeight, new Thickness(Look.PaneInset, 0, Look.PaneInset, 6));
            _header = header;
            var grid = new Grid { RowDefinitions = { new() { Height = GridLength.Auto }, new(), new() { Height = GridLength.Auto } }, Children = { header, Scroll, Bottom } };
            Grid.SetRow(Scroll, 1);
            Grid.SetRow(Bottom, 2);
            Root = new Border { Child = grid, CornerRadius = Look.Radius, BorderThickness = new Thickness(1) };
            AutomationProperties.SetAutomationId(Root, $"home.pane[{index}]");
            AutomationProperties.SetAutomationId(header, $"home.pane.header[{index}]");
            AutomationProperties.SetAutomationId(Title, $"home.pane.title[{index}]");
        }

        public void Color(Look look)
        {
            look.Frame(Root, look.Pane);
            (Title.Foreground, Note.Foreground) = (look.Brush("Label"), look.Brush("Secondary"));
        }
    }

    private readonly HomeSession _session;
    private readonly Func<string, string> _text;
    private readonly Pane _courses = new(0), _lessons = new(1), _files = new(2);
    private readonly StackPanel _notices = new() { Spacing = 8 };
    private readonly Grid _panes = new() { ColumnSpacing = Look.PaneGap, RowSpacing = Look.PaneGap };
    private readonly Grid _page = new() { Margin = new Thickness(Look.PageInset, 12, Look.PageInset, Look.PageInset), RowDefinitions = { new() { Height = GridLength.Auto }, new() } };
    private readonly ScrollViewer _scroll;
    private readonly Toast _toast;
    private readonly Action<HomeLayout> _choose;
    private readonly Action _add;
    private HomeLayoutSwitch? _layouts;
    private readonly StackPanel _beside = new() { Orientation = Orientation.Horizontal, Spacing = 8 };
    /// <summary>The study timer's button (#951), left of the layouts.</summary>
    public UIElement? Timer { get; init; }
    private Look _look;
    /// <summary>The user's text size, 1 to 2.25: what has a height of its own grows with it.</summary>
    private double _scale = 1;
    private HomePage? _shown;

    /// <param name="choose">The user chose another layout, which comes back with <see cref="SetLayout"/>.</param>
    /// <param name="add">Asks for a Webex link, see <see cref="CanAdd"/>.</param>
    public HomeView(HomeSession session, Func<string, string> text, HomeLayout layout, Action<HomeLayout> choose, Action add)
    {
        (_session, _text, _look, _choose, _add) = (session, text, Look.Of(this), choose, add);
        session.Layout = layout;
        foreach (var pane in new[] { _courses, _lessons, _files }) _panes.Children.Add(pane.Root);
        AutomationProperties.SetAutomationId(_page, "home");
        _page.Children.Add(_notices);
        _page.Children.Add(_panes);
        Grid.SetRow(_panes, 1);
        _scroll = new ScrollViewer { Content = _page, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        _toast = new Toast("home.toast", _scroll, session.HideToast);
        Content = new Grid { Children = { _scroll, _toast } };
        var undo = new KeyboardAccelerator { Key = Windows.System.VirtualKey.Z, Modifiers = Windows.System.VirtualKeyModifiers.Control };
        undo.Invoked += (_, e) =>
        {
            // In a field it takes back what was typed; under a preview or a dialog the page does nothing.
            if (_preview is not null || Look.IsUnderDialog(XamlRoot) || FocusManager.GetFocusedElement(XamlRoot) is TextBox) return;
            e.Handled = true;
            session.Undo();
        };
        KeyboardAccelerators.Add(undo);
        KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;

        _scroll.SizeChanged += (_, _) => Arrange();
        _notices.SizeChanged += (_, _) => Arrange();
        _courses.Scroll.SizeChanged += (_, _) => FitCourses();
        _lessons.Scroll.VerticalAlignment = VerticalAlignment.Top;
        _lessons.Scroll.Margin = _files.Scroll.Margin = new Thickness(0, 0, 0, 9); // here and not in the list, whose last row in sight is whole
        // Also said on the way into the window, where nothing changed, and out of it, where nobody looks.
        Look.Follow(this, () => { if (IsLoaded && _shown is { } shown && !Look.Of(this).HasColoursOf(_look)) Draw(shown, redraw: true); });
        // Not here: only a page that is in the window knows the window's theme, and would draw everything twice.
        Loading += (_, _) => { if (_shown is null) session.Open(page => Draw(page, redraw: false)); };
        Unloaded += (_, _) => { if (!IsLoaded) _preview?.Close(); };
    }

    public void SetLayout(HomeLayout layout) => _session.Layout = layout;

    // ----- Where the panes are -----

    private void Arrange()
    {
        if (_shown is not { } shown || _scroll.ActualWidth == 0) return;
        bool wide = _scroll.ActualWidth >= SideBySide, column = shown.Layout == HomeLayout.Column;
        var (columns, rows) = (_panes.ColumnDefinitions, _panes.RowDefinitions);
        columns.Clear();
        rows.Clear();
        _lessons.Root.Visibility = shown.ShowsLessons ? Visibility.Visible : Visibility.Collapsed;
        if (!wide)
        {
            for (int i = 0; i < 3; i++) rows.Add(new RowDefinition { Height = GridLength.Auto });
            Place(_courses, 0, 0);
            Place(_lessons, 1, 0);
            Place(_files, shown.ShowsLessons ? 2 : 1, 0);
        }
        else
        {
            columns.Add(new ColumnDefinition { Width = new GridLength(column ? 2 : 5, GridUnitType.Star) });
            columns.Add(new ColumnDefinition { Width = new GridLength(column ? 3 : 6, GridUnitType.Star) });
            rows.Add(new RowDefinition { Height = new GridLength(1.2, GridUnitType.Star) });
            rows.Add(new RowDefinition());
            Place(_courses, 0, 0, rows: 2);
            Place(_lessons, 0, 1);
            Place(_files, shown.ShowsLessons ? 1 : 0, 1, rows: shown.ShowsLessons ? 1 : 2);
        }
        // As tall as the window, so that each pane scrolls by itself.
        _page.Height = wide ? Math.Max(Shortest + _notices.ActualHeight, _scroll.ActualHeight - _page.Margin.Top - _page.Margin.Bottom) : double.NaN;
        FitCourses();
        FitRows();

        static void Place(Pane pane, int row, int column, int rows = 1, int columns = 1)
        {
            Grid.SetRow(pane.Root, row);
            Grid.SetColumn(pane.Root, column);
            Grid.SetRowSpan(pane.Root, rows);
            Grid.SetColumnSpan(pane.Root, columns);
        }
    }

    /// <summary>The two lists end after a whole row. Again when their rows have other heights, which are known once they are laid out.</summary>
    private void FitRows()
    {
        if (_shown is not { } shown || _lessons.Scroll.Content is not StackPanel lessons || _files.Scroll.Content is not StackPanel files) return;
        var rows = _panes.RowDefinitions;
        double space = HomeSplit.Space;
        if (_panes.ColumnDefinitions.Count > 0)
        {
            double[] first = shown.ShowsLessons ? Heights(lessons) : [], second = Heights(files);
            if (second.Contains(0) || first.Contains(0)) return; // not laid out yet
            double around = shown.ShowsLessons ? _lessons.Around + _panes.RowSpacing : 0;
            (double top, space) = HomeSplit.Of(_page.Height - _notices.ActualHeight - _notices.Margin.Bottom - around - _files.Around, 1.2, first, second);
            if (shown.ShowsLessons) rows[0].Height = new GridLength(_lessons.Around + top);
        }
        (lessons.Spacing, files.Spacing) = (space, space);

        static double[] Heights(StackPanel list) => [.. list.Children.Cast<FrameworkElement>().Select(row => row.ActualHeight + row.Margin.Top + row.Margin.Bottom)];
    }

    // ----- Drawing. A pane that says the same stays as it is. -----

    private void Draw(HomePage page, bool redraw)
    {
        var focused = Focused();
        var state = focused?.FocusState ?? FocusState.Unfocused;
        redraw |= _shown is null;
        var before = _shown;
        _shown = page;
        if (redraw)
        {
            _look = Look.Of(this);
            _scale = new Windows.UI.ViewManagement.UISettings().TextScaleFactor;
            foreach (var pane in new[] { _courses, _lessons, _files }) pane.Color(_look);
            _layouts = new HomeLayoutSwitch(_text, _choose); // WinUI reads the brushes of a button once
            // The timer's button stays the same: only the switch is made again.
            if (_beside.Children.Count > (Timer is null ? 0 : 1)) _beside.Children.RemoveAt(_beside.Children.Count - 1);
            else if (Timer is not null) _beside.Children.Add(Timer);
            _beside.Children.Add(_layouts);
            _courses.Trailing.Content = _beside;
        }
        if (redraw) DrawAdd();
        if (redraw || !before!.Notices.Equals(page.Notices)) DrawNotices(page);
        if (redraw || !before!.HasCoursesOf(page)) DrawCourses(page);
        if (redraw || before!.Layout != page.Layout) _layouts!.Show(_look, page.Layout);
        (_courses.Title.Text, _courses.Note.Text, _lessons.Title.Text, _lessons.Note.Text) = (page.CoursesTitle, page.CoursesNote, page.LessonsTitle, page.LessonsNote);
        if (redraw || !before!.Lessons.Equals(page.Lessons) || before.LessonsEmpty != page.LessonsEmpty || before.MoreLessons != page.MoreLessons) DrawLessons(page);
        if (redraw || !before!.Files.Equals(page.Files) || !before.OtherFiles.Equals(page.OtherFiles) || before.ToResolve != page.ToResolve
            || before.FilesEmpty != page.FilesEmpty || before.HasNewFiles != page.HasNewFiles || before.Renaming != page.Renaming || _filesAreOld)
        {
            // What arrives while the user types a name waits: another field would lose the place in the text.
            _filesAreOld = !redraw && page.Renaming is not null && before!.Renaming == page.Renaming && focused is TextBox;
            if (!_filesAreOld) DrawFiles(page);
        }
        (_files.Title.Text, _files.Note.Text) = (page.FilesTitle, page.FilesNote);
        if (redraw || before!.Toast != page.Toast)
            _toast.Show(_look, _scale, page.Toast?.Text, page.Toast switch { { IsTrash: true } => "\uE74D", { CanUndo: false } => "\uE7BA", _ => "\uE73E" },
                page.Toast?.CanUndo == true ? (_text(page.Toast.IsTrash ? "download_again_480ba9" : "undo_524dfc"), _session.Undo) : null, before?.Toast?.Text != page.Toast?.Text);
        Arrange();
        if (before is not null && before.Layout != page.Layout) Enter(_courses.Scroll, _courses.Bottom);
        if (focused is not null) KeepFocus(focused, state);
    }

    /// <summary>Another layout comes in from just below.</summary>
    private static void Enter(params UIElement[] parts)
    {
        if (!new Windows.UI.ViewManagement.UISettings().AnimationsEnabled) return;
        foreach (var part in parts)
        {
            (part.OpacityTransition, part.TranslationTransition) = (null, null);
            (part.Opacity, part.Translation) = (0, new(0, 6, 0));
        }
        parts[0].DispatcherQueue.TryEnqueue(() =>
        {
            foreach (var part in parts)
            {
                (part.OpacityTransition, part.TranslationTransition) = (new ScalarTransition { Duration = Entrance }, new Vector3Transition { Duration = Entrance });
                (part.Opacity, part.Translation) = (1, default);
            }
        });
    }

    private void DrawNotices(HomePage page)
    {
        _notices.Children.Clear();
        for (int i = 0; i < page.Notices.Count; i++)
        {
            var notice = page.Notices[i];
            var bar = new InfoBar { Severity = notice.IsNews ? InfoBarSeverity.Informational : InfoBarSeverity.Warning, IsOpen = true, IsClosable = notice.IsNews, Title = notice.Title, Message = notice.Detail };
            if (notice.IsNews) bar.CloseButtonClick += (_, _) => _session.DismissNews();
            AutomationProperties.SetAutomationId(bar, $"home.notice[{i}]");
            if (notice.Action is { } action)
            {
                bar.ActionButton = new Button { Content = action };
                AutomationProperties.SetAutomationId(bar.ActionButton, $"home.notice.action[{i}]");
                AutomationProperties.SetName(bar.ActionButton, $"{action}: {notice.Title}");
                bar.ActionButton.Click += (_, _) => _session.Act(notice);
            }
            _notices.Children.Add(bar);
        }
        _notices.Margin = new Thickness(0, 0, 0, page.Notices.Count > 0 ? Look.PaneGap : 0);
    }

    private void DrawLessons(HomePage page)
    {
        var rows = Rows();
        if (page.LessonsEmpty is { } empty) rows.Children.Add(Note(empty));
        for (int i = 0; i < page.Lessons.Count; i++) rows.Children.Add(Lesson(page.Lessons[i], i));
        if (page.MoreLessons is { } more)
        {
            var text = _look.Text(more, "CaptionStrong", "Secondary");
            text.Margin = new Thickness(10, 0, 10, 0);
            AutomationProperties.SetAutomationId(text, "home.toWatch.more");
            var link = _look.Plain(Coloured(_look.Text(_text("watchlist_10783e"), "CaptionStrong"), _look.Brush("NewInk")), _text("watchlist_c24fbf"), "home.toWatch.all", _session.OpenWatchlist);
            rows.Children.Add(Look.Row(8, null, text, link));
        }
        _lessons.Scroll.Content = rows;
    }

    /// <summary>Whether a lesson can be added now with a Webex link. The window says it, also when nothing on the page changes with it (#911).</summary>
    public bool CanAdd
    {
        get;
        set
        {
            if (field == value) return;
            field = value;
            if (_shown is not null) DrawAdd(); // before that it does not know the window's theme
        }
    }

    private void DrawAdd() => _lessons.Trailing.Content = CanAdd ? AddButton() : null;

    private Button AddButton()
    {
        var words = Look.Line(6, Look.Icon("\uE710", 12, _look.Brush("Label")), _look.Text(_text("from_webex_link_2c8b48"), "Body"));
        var button = _look.Raised(words, _text("add_a_lesson_with_a_webex_link_6b215e"), "home.toWatch.add", _add);
        (button.MinHeight, button.Padding) = (32, new Thickness(12, 0, 12, 0));
        ToolTipService.SetToolTip(button, $"{_text("add_a_lesson_with_a_webex_link_6b215e")} (Ctrl+N)");
        return button;
    }

    private Grid Lesson(HomeLessonRow lesson, int index)
    {
        // Over the row and not in it: a box inside a button could not be reached with the keyboard.
        var check = LessonCheck.Of(lesson.Title, false, lesson.HasCheckbox, lesson.CanCheck, $"home.toWatch.check[{index}]", _text, at => _session.Tick(lesson, at));
        (check.HorizontalAlignment, check.VerticalAlignment, check.Margin) = (HorizontalAlignment.Left, VerticalAlignment.Center, new Thickness(10, 0, 0, 0));
        var button = Row(Look.Row(Gap, Look.Line(Gap, new Border { Width = 28 }, _look.CoursePill(lesson.Course, lesson.Hue)),
            new StackPanel { Children = { _look.Text(lesson.Title, "BodyStrong"), _look.Text(lesson.Detail, "Caption", "Secondary") } },
            _look.Text(lesson.Amount, "Caption", "Secondary")),
            Said(lesson.CourseName, lesson.Title, lesson.Detail, lesson.Amount), $"home.toWatch.row[{index}]", () => _session.Play(lesson));
        button.Tag = $"lesson {lesson.Id}";
        ToolTipService.SetToolTip(button, lesson.Title);
        AutomationProperties.SetHelpText(button, _text("play_15ccab"));
        var tick = Item("mark_as_done_fa58b8", () => _session.Tick(lesson, null));
        tick.IsEnabled = lesson.CanCheck;
        var watch = Item(lesson.InWatchlist ? "remove_from_watchlist_5cc2b2" : "add_to_watchlist_1611e5", () => _session.Watch(lesson));
        button.ContextFlyout = new MenuFlyout { Items = { Item("play_15ccab", () => _session.Play(lesson)), tick, watch, Item("open_the_course_in_beepbar_37023a", () => _session.OpenCourse(lesson.CourseId)) } };
        return new Grid { Children = { button, check } };
    }

    private void DrawFiles(HomePage page)
    {
        var link = _look.Plain(Coloured(_look.Text(_text("all_updates_6495e6"), "CaptionStrong"), _look.Brush("NewInk")), _text("what_s_new_4e976d"), "home.newFiles.all", _session.OpenNews);
        link.Padding = new Thickness(6, 4, 6, 4);
        (_files.Trailing.Content, _files.Trailing.Margin) = (page.HasNewFiles ? link : null, new Thickness(0, 0, -6, 0));

        var rows = Rows();
        if (page.ToResolve is { } waiting)
        {
            var banner = Look.Filled(Look.Row(8, Look.Dot(8, _look.Brush("Warn")),
                Look.Line(4, _look.Text(waiting, "CaptionStrong"), _look.Text(_text("choose_what_to_keep_2ffa54"), "Caption", "Secondary")), Chevron()),
                $"{waiting}, {_text("choose_what_to_keep_bccf54")}", "home.newFiles.banner", _look.Brush("Fill"), _session.OpenNews, _look.Brush("Fill2"), _look.Held);
            (banner.MinHeight, banner.Padding, banner.Margin) = (36, new Thickness(10, 0, 10, 0), new Thickness(0, 0, 0, 4));
            rows.Children.Add(Stretch(banner));
        }
        if (page.FilesEmpty is { } empty) rows.Children.Add(Note(empty));
        for (int i = 0; i < page.Files.Count; i++) rows.Children.Add(File(page.Files[i], $"home.newFiles.row[{i}]"));
        if (page.OtherFiles.Count > 0)
        {
            var title = _look.Text(_text("other_recent_files_bc8762"), "CaptionStrong", "Secondary");
            title.Margin = new Thickness(10, 10, 10, 4);
            AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level3);
            rows.Children.Add(title);
            for (int i = 0; i < page.OtherFiles.Count; i++) rows.Children.Add(File(page.OtherFiles[i], $"home.otherFiles.row[{i}]"));
        }
        _files.Scroll.Content = rows;
    }

    private FrameworkElement File(HomeFileRow file, string id)
    {
        if (_shown?.Renaming == (file.CourseId, file.Id)) return Field(file);
        string fresh = _text("new_373317");
        var button = Row(Look.Row(10, FileIcon.Of(_look, file.Name),
            new StackPanel { Children = { _look.Text(file.Name, "BodyStrong"), Look.Row(6, Look.Dot(8, _look.Course(file.Hue)), _look.Text(file.Place, "Caption", "Secondary"), null) } },
            Look.Line(10, file.IsNew ? _look.Pill(fresh, _look.Brush("NewBackground"), _look.NewInk) : null, _look.Text(file.Time, "Caption", "Secondary"))),
            Said(file.Name, file.Place, file.Time), id, () => _session.OpenFile(file));
        AutomationProperties.SetItemStatus(button, file.IsNew ? fresh : "");
        button.Tag = $"file {file.Id}";
        ToolTipService.SetToolTip(button, file.Name);
        button.PreviewKeyDown += (_, e) => e.Handled = Press(file, e.Key, CourseList.Modifiers(), e.KeyStatus.WasKeyDown);
        var menu = new MenuFlyout();
        menu.Opening += (_, _) => Fill(menu, file);
        button.ContextFlyout = menu;
        return button;
    }

    // ----- Parts -----

    private StackPanel Rows()
    {
        var rows = new StackPanel { Spacing = HomeSplit.Space, Padding = new Thickness(9, 0, 9, 0) };
        rows.SizeChanged += (_, _) => FitRows();
        return rows;
    }

    private Button Row(FrameworkElement content, string name, string id, Action click)
    {
        var button = _look.Plain(content, name, id, click);
        (button.MinHeight, button.Padding) = (RowHeight, new Thickness(10, 0, 10, 0));
        return Stretch(button);
    }

    private TextBlock Note(string text)
    {
        var note = _look.Text(text, "Caption", "Secondary");
        (note.TextWrapping, note.TextTrimming, note.Margin) = (TextWrapping.Wrap, TextTrimming.None, new Thickness(10, 8, 10, 12));
        return note;
    }

    private MenuFlyoutItem Item(string key, Action click)
    {
        var item = new MenuFlyoutItem { Text = _text(key) };
        item.Click += (_, _) => click();
        return item;
    }

    private FontIcon Chevron() => Look.Icon("\uE76C", 10, _look.Brush("Secondary"));
    private static string Said(params string?[] parts) => string.Join(", ", parts.Where(part => !string.IsNullOrEmpty(part)));

    private static TextBlock Coloured(TextBlock text, Brush ink)
    {
        text.Foreground = ink;
        return text;
    }

    private static Button Stretch(Button button)
    {
        (button.HorizontalAlignment, button.HorizontalContentAlignment) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch);
        return button;
    }

    // ----- The keyboard stays where it was when what it was on is drawn again -----

    private Control? Focused() => XamlRoot is not null && FocusManager.GetFocusedElement(XamlRoot) is Control control && IsInside(control) ? control : null;

    private bool IsInside(DependencyObject? element)
    {
        for (; element is not null; element = VisualTreeHelper.GetParent(element))
            if (ReferenceEquals(element, this)) return true;
        return false;
    }

    private void KeepFocus(Control focused, FocusState state)
    {
        UpdateLayout();
        if (IsInside(focused) || !_session.IsActive) return; // or the focus would bring the window with it
        // WinUI has already moved it to whatever came next.
        string id = AutomationProperties.GetAutomationId(focused);
        // The same lesson, file or course, wherever it is now: Enter must not open another one. Else the same place.
        var again = (focused.Tag is string item ? Find(this, control => control.Tag is string tag && tag == item) : null)
            ?? Find(this, control => AutomationProperties.GetAutomationId(control) == id) ?? Find(this, control => AutomationProperties.GetAutomationId(control) is "home.course.open[0]" or "home.week.slot[0]" or "home.mosaic.tile[0]" or "home.semester.course[0]");
        again?.Focus(state == FocusState.Unfocused ? FocusState.Programmatic : state);

        static Control? Find(DependencyObject parent, Predicate<Control> wanted)
        {
            for (int i = 0; i < VisualTreeHelper.GetChildrenCount(parent); i++)
            {
                var child = VisualTreeHelper.GetChild(parent, i);
                if (child is Control control && wanted(control)) return control;
                if (Find(child, wanted) is { } found) return found;
            }
            return null;
        }
    }
}
