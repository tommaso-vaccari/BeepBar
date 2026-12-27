using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace BeepBar.App;

/// <summary>The page of a lecture (#490): the video, what it is, and the lessons after it.</summary>
internal sealed partial class LectureView : UserControl
{
    private const double Gap = 12, SideWidth = 336, TwoColumns = 760, RowHeight = 52, HeaderHeight = 48;

    private readonly LectureSession _session;
    private readonly Func<string, string> _text;
    private readonly Border _slot = new();
    private readonly Grid _columns = new() { ColumnSpacing = Gap, RowSpacing = Gap };
    private readonly StackPanel _left = new() { Spacing = Gap };
    private readonly ScrollViewer _scroll;
    private readonly Grid _about = new() { ColumnSpacing = Gap, ColumnDefinitions = { new(), new() { Width = GridLength.Auto } } };
    private readonly InfoBar _problem = new() { IsClosable = false, Severity = InfoBarSeverity.Warning, Visibility = Visibility.Collapsed };
    private readonly TextBlock _sideTitle = new(), _sideNote = new() { TextTrimming = TextTrimming.CharacterEllipsis };
    private readonly CourseList _list;
    private readonly Border _side = new() { CornerRadius = Look.Radius, BorderThickness = new Thickness(1) };
    private readonly Action<LecturePage> _named;
    private readonly Action<bool> _canLink;
    private readonly CourseList _files;
    private readonly TextBlock _filesTitle = new(), _filesNote = new() { TextTrimming = TextTrimming.CharacterEllipsis };
    private readonly Border _materials = new() { CornerRadius = Look.Radius, BorderThickness = new Thickness(1), Visibility = Visibility.Collapsed };
    private QuickLook? _preview;
    private Look _look;
    private LecturePage? _shown;
    private readonly string _lesson;
    private readonly long _course;
    private bool _opened, _isWide = true;

    /// <summary>The video, which the window can take from here (<see cref="Lend"/>).</summary>
    public LectureStage Stage { get; }

    /// <param name="named">What the page is called is known, or is another.</param>
    /// <param name="canLink">Whether the buttons for its page on Webex do something.</param>
    public LectureView(LectureSession session, string lesson, long course, Func<string, string> text, LectureStage stage, Action<LecturePage> named, Action<bool> canLink)
    {
        (_session, _lesson, _course, _text, _look, Stage, _named, _canLink) = (session, lesson, course, text, Look.Of(this), stage, named, canLink);
        (_sideTitle.Text, _sideTitle.Style, _sideNote.Style) = (text("next_lessons_87f451"), (Style)Application.Current.Resources["BbSubtitleTextStyle"], (Style)Application.Current.Resources["BbCaptionTextStyle"]);
        AutomationProperties.SetHeadingLevel(_sideTitle, AutomationHeadingLevel.Level2);
        AutomationProperties.SetAutomationId(_problem, "lecture.problem");
        AutomationProperties.SetAutomationId(_about, "lecture.about");
        AutomationProperties.SetAutomationId(_side, "lecture.next");

        _slot.Child = stage;
        _slot.SizeChanged += (_, e) => _slot.Height = Math.Round(e.NewSize.Width * 9 / 16);

        (_filesTitle.Text, _filesTitle.Style, _filesNote.Text, _filesNote.Style) = (text("materials_for_this_lesson_e5d8cd"), _sideTitle.Style, text("double_click_to_preview_f79a79"), _sideNote.Style);
        AutomationProperties.SetHeadingLevel(_filesTitle, AutomationHeadingLevel.Level2);
        AutomationProperties.SetAutomationId(_materials, "lecture.materials");
        _files = new CourseList("lecture.materials.list", _filesTitle.Text, row => FileRow((CourseFileRow)row)) { SelectionMode = ListViewSelectionMode.Single, Menu = row => FileMenu((CourseFileRow)row), Press = Press };
        _files.DoubleClicked += row => Preview((CourseFileRow)row);
        _files.Entered += row => session.OpenFile((CourseFileRow)row);
        _materials.Child = Pane(_filesTitle, _filesNote, _files);
        _files.MaxHeight = 480; // more than that scrolls inside, and only the rows that are seen are drawn
        Unloaded += (_, _) => _preview?.Close();

        foreach (var part in new UIElement[] { _slot, _problem, _about, _materials }) _left.Children.Add(part);
        _scroll = new ScrollViewer { Content = _left, Padding = new Thickness(0, 0, Gap, 20), Margin = new Thickness(0, 0, -Gap, 0), IsTabStop = false }; // the bar is between the panes, not over the video

        _list = new CourseList("lecture.next.list", _sideTitle.Text, row => Row((LectureRow)row)) { SelectionMode = ListViewSelectionMode.Single };
        _list.Clicked += row => session.Go((LectureRow)row);
        _list.Entered += row => session.Go((LectureRow)row);
        _side.Child = Pane(_sideTitle, _sideNote, _list);

        _columns.Children.Add(_scroll);
        _columns.Children.Add(_side);
        Content = new Grid { Padding = new Thickness(20, 4, 20, 0), Children = { _columns } };
        Arrange(wide: true);
        SizeChanged += (_, e) => { if (e.NewSize.Width >= TwoColumns != _isWide) Arrange(!_isWide); };
        ActualThemeChanged += (_, _) => { if (_opened) Draw(_shown!, redraw: true); };
        // Not here: only a page that is in the window knows the window's theme, and would draw everything twice.
        Loading += (_, _) =>
        {
            if (_opened) Draw(_shown!, redraw: true);
            else Open();
        };
        Loaded += (_, _) => { if (stage.Size == LectureSize.Page && XamlRoot is not null && FocusManager.GetFocusedElement(XamlRoot) is not TextBox) stage.Focus(FocusState.Programmatic); };
    }

    private static Grid Pane(TextBlock title, TextBlock note, CourseList list)
    {
        var header = Look.Row(10, title, note, null);
        (header.MinHeight, header.Padding) = (HeaderHeight, new Thickness(19, 0, 15, 0));
        Grid.SetRow(list, 1);
        return new Grid { RowDefinitions = { new() { Height = GridLength.Auto }, new() }, Children = { header, list } };
    }

    /// <summary>Under a video that has the whole screen a page is never loaded, and has to be told.</summary>
    public void Open()
    {
        _opened = true;
        _session.Open(_lesson, _course, page => Draw(page, redraw: _shown is null), Stage.Draw);
    }

    /// <summary>Gives the video to the window, or takes it back.</summary>
    public void Lend(bool lent) => _slot.Child = lent ? null : Stage;

    /// <summary>A narrow page has the lessons below the video.</summary>
    private void Arrange(bool wide)
    {
        _isWide = wide;
        _columns.ColumnDefinitions.Clear();
        _columns.RowDefinitions.Clear();
        _columns.ColumnDefinitions.Add(new());
        if (wide)
        {
            _columns.ColumnDefinitions.Add(new() { Width = new GridLength(SideWidth) });
            if (!_columns.Children.Contains(_side))
            {
                _left.Children.Remove(_side);
                _columns.Children.Add(_side);
            }
            Grid.SetColumn(_side, 1);
            (_side.Margin, _side.MaxHeight) = (new Thickness(0, 0, 0, 20), double.PositiveInfinity);
        }
        else
        {
            _columns.Children.Remove(_side);
            _left.Children.Add(_side);
            (_side.Margin, _side.MaxHeight) = (default, 480); // its list draws only the rows that are seen
        }
    }

    private void Draw(LecturePage page, bool redraw)
    {
        var before = _shown;
        _shown = page;
        if (redraw)
        {
            _look = Look.Of(this);
            foreach (var pane in new[] { _side, _materials }) (pane.Background, pane.BorderBrush) = (_look.Brush("Surface"), _look.Brush("Hairline"));
            _sideTitle.Foreground = _filesTitle.Foreground = _look.Brush("Label");
            _sideNote.Foreground = _filesNote.Foreground = _look.Brush("Secondary");
        }
        if (before is null || (before.Title, before.Day) != (page.Title, page.Day)) _named(page);
        if (before?.CanLink != page.CanLink) _canLink(page.CanLink);
        Stage.Draw(page);
        _sideNote.Text = page.UpcomingNote;
        (_problem.IsOpen, _problem.Message, _problem.Visibility) = (page.Problem is not null, page.Problem ?? "", page.Problem is null ? Visibility.Collapsed : Visibility.Visible);
        if (redraw || before! with { Notice = null, Problem = null, Upcoming = page.Upcoming, Files = page.Files, CanLink = page.CanLink, UpcomingNote = "" } != page with { Notice = null, Problem = null, UpcomingNote = "" }) DrawAbout(page);
        if (redraw || !before!.Files.Equals(page.Files))
        {
            _materials.Visibility = page.Files.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
            _files.Show([.. page.Files.Select((row, i) => new CourseList.Row(row.Id!, $"lecture.materials.row[{i}]", row, string.Join(", ", new[] { row.Name, row.Badge, Place(row) }.Where(part => part.Length > 0))))],
                redraw, _session.IsActive);
            _preview?.Refresh();
        }
        if (redraw || !before!.Upcoming.Equals(page.Upcoming))
            _list.Show([.. page.Upcoming.Select((row, i) => new CourseList.Row(row.Id, $"lecture.next.row[{i}]", row, string.Join(", ", new[] { row.Title, row.IsDone ? _text("done_e41fd4") : "", row.Detail, row.Amount }.Where(part => part.Length > 0))))],
                redraw, _session.IsActive);
    }

    private void DrawAbout(LecturePage page)
    {
        string? focused = XamlRoot is not null && FocusManager.GetFocusedElement(XamlRoot) is Button button ? AutomationProperties.GetAutomationId(button) : null;
        _about.Children.Clear();
        var title = _look.Text(page.Name, "Subtitle");
        (title.TextWrapping, title.MaxLines) = (TextWrapping.Wrap, 3);
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level2);
        AutomationProperties.SetAutomationId(title, "lecture.title");
        var meta = Look.Row(8, page.Course.Length > 0 ? _look.CoursePill(page.Course, page.Hue) : null, _look.Text(page.Meta, "Caption", "Secondary"), null);
        var done = _look.Raised(Look.Line(8, Look.Check(12, _look.Brush(page.IsDone ? "Ok" : "Label")), _look.Text(_text(page.IsDone ? "done_e41fd4" : "mark_as_done_fa58b8"), "Body")),
            _text(page.IsDone ? "mark_as_to_do_220f3d" : "mark_as_done_fa58b8"), "lecture.done", _session.MarkDone);
        Look.Enable(done, page.CanCheck);
        ToolTipService.SetToolTip(done, $"{_text(page.IsDone ? "mark_as_to_do_220f3d" : "mark_as_done_fa58b8")} ({_text("KeyShift")}+F)");
        string watching = _text(page.InWatchlist ? "remove_from_watchlist_5cc2b2" : "add_to_watchlist_d43743");
        var watch = _look.Raised(Look.Line(8, ShellIcons.Bookmark(16, _look.Brush(page.InWatchlist ? "Accent" : "Label"), page.InWatchlist), _look.Text(_text(page.InWatchlist ? "in_watchlist_7f5322" : "watchlist_c24fbf"), "Body")), watching, "lecture.watchlist", _session.Watch);
        Look.Enable(watch, page.CanWatch);
        ToolTipService.SetToolTip(watch, $"{watching} (Ctrl+D)");
        foreach (var each in new[] { done, watch }) (each.Height, each.Padding) = (32, new Thickness(12, 0, 12, 0));
        var words = new StackPanel { Spacing = 4, Children = { title, meta } };
        var buttons = Look.Line(8, done, watch);
        buttons.VerticalAlignment = VerticalAlignment.Top;
        Grid.SetColumn(buttons, 1);
        _about.Children.Add(words);
        _about.Children.Add(buttons);
        // The button that was pressed is another one now.
        if (focused is not null && new[] { done, watch }.FirstOrDefault(each => AutomationProperties.GetAutomationId(each) == focused) is { } again)
        {
            _about.UpdateLayout();
            again.Focus(FocusState.Programmatic);
        }
    }

    // ----- The files -----

    private static string Place(CourseFileRow file) => EngineText.Join(CourseFiles.Folder(file.Path), file.Size);

    private Grid FileRow(CourseFileRow file)
    {
        var line = Look.Row(12, FileIcon.Of(_look, file.Name), new StackPanel { Spacing = 1, Children = { _look.Text(file.Name, "BodyStrong"), _look.Text(Place(file), "Caption", "Secondary") } }, null);
        (line.MinHeight, line.Padding) = (RowHeight, new Thickness(4, 0, 8, 0));
        return line;
    }

    private bool Press(object data, VirtualKey key, VirtualKeyModifiers modifiers)
    {
        var file = (CourseFileRow)data;
        switch (key, modifiers)
        {
            case (VirtualKey.Space, VirtualKeyModifiers.None): Preview(file); return true;
            case (VirtualKey.R, VirtualKeyModifiers.Control | VirtualKeyModifiers.Menu): _session.Reveal(file); return true;
            case (VirtualKey.C, VirtualKeyModifiers.Control | VirtualKeyModifiers.Shift): Copy(file); return true;
            default: return false;
        }
    }

    private void Preview(CourseFileRow file)
    {
        if (_preview is not null || _shown is not { } page) return;
        _preview = new QuickLook(this, _session, file, page.Course, page.Hue, 1, _text);
        _preview.Closed += last =>
        {
            _preview = null;
            if (IsLoaded) _files.Go(last.Id!, focus: _session.IsActive);
        };
        _preview.Open();
    }

    private void Copy(CourseFileRow file)
    {
        if (_session.Find(file) is { } path) ClipboardText.Copy(path);
    }

    internal MenuFlyout FileMenu(CourseFileRow file)
    {
        bool isThere = _session.Find(file) is not null;
        var menu = new MenuFlyout();
        Add("open_50fe3c", "\uE7C3", () => _session.OpenFile(file), _text("KeyEnter"));
        Add("ShellShowInExplorer", "\uE838", () => _session.Reveal(file), "Ctrl+Alt+R");
        Add("copy_path_9fac60", "\uE71B", () => Copy(file), $"Ctrl+{_text("KeyShift")}+C");
        return menu;

        void Add(string key, string glyph, Action click, string keys)
        {
            var item = new MenuFlyoutItem { Text = _text(key), Icon = new FontIcon { Glyph = glyph }, IsEnabled = isThere, KeyboardAcceleratorTextOverride = keys };
            item.Click += (_, _) => click();
            menu.Items.Add(item);
        }
    }

    private Grid Row(LectureRow row)
    {
        var words = new StackPanel { Spacing = 1, Children = { _look.Text(row.Title, "BodyStrong", row.IsDone ? "Secondary" : "Label"), _look.Text(row.Detail, "Caption", "Secondary") } };
        var line = Look.Row(12, LessonCheck.Of(row.Title, row.IsDone, row.HasCheckbox, row.CanCheck, "lecture.next.check", _text, () => _session.Tick(row)), words, _look.Text(row.Amount, "Caption", "Secondary"));
        (line.MinHeight, line.Padding) = (RowHeight, new Thickness(4, 0, 8, 0));
        return line;
    }
}
