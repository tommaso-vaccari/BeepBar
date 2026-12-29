using System.Globalization;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Windows.System;

namespace BeepBar.App;

/// <summary>What the user does to the lessons of a course: the boxes, the menu, the keys and the bar of the selected ones.</summary>
internal sealed partial class CourseView
{
    /// <summary>In place of a glyph: the icon of the watchlist in the navigation.</summary>
    private const string Bookmark = "bookmark";

    private readonly StackPanel _lessonBars = new() { Spacing = 8, Margin = new Thickness(Gap, 0, Gap, 8) };
    private readonly InfoBar _lessonNotice = new() { IsClosable = false, Severity = InfoBarSeverity.Informational }, _lessonProblem = new() { IsClosable = false, Severity = InfoBarSeverity.Warning };
    private readonly Border _selection = new() { BorderThickness = new Thickness(0, 1, 0, 0), Visibility = Visibility.Collapsed };
    private readonly TextBlock _selected = new() { VerticalAlignment = VerticalAlignment.Center };
    private Button _addLesson = null!, _markSelected = null!, _listSelected = null!, _signIn = null!;

    /// <summary>The lessons a command is for: the selected ones, when <paramref name="row"/> is one of them.</summary>
    private CourseLessonRow[] Chosen(CourseLessonRow row)
    {
        var selected = _lessonList.Selected.Cast<CourseLessonRow>().ToArray();
        return selected.Contains(row) ? selected : [row];
    }

    /// <summary>The button that goes after the filter.</summary>
    private Button SetUpLessons(Action add)
    {
        (_lessonList.SelectionMode, _lessonList.Menu, _lessonList.Press) = (ListViewSelectionMode.Extended, row => LessonMenu((CourseLessonRow)row), PressLesson);
        _lessonList.DoubleClicked += row => _session.Play((CourseLessonRow)row);
        _lessonList.Entered += row => _session.Play((CourseLessonRow)row);
        _lessonList.SelectionChanged += (_, _) => DrawSelection(redraw: false);

        AutomationProperties.SetAutomationId(_lessonNotice, "course.lessons.notice");
        AutomationProperties.SetAutomationId(_lessonProblem, "course.lessons.problem");
        _lessonBars.Children.Add(_lessonNotice);
        _lessonBars.Children.Add(_lessonProblem);
        _signIn = new Button { Content = _text("sign_in_with_polimi_569c1c") };
        AutomationProperties.SetAutomationId(_signIn, "course.lessons.notice.signIn");
        _signIn.Click += (_, _) => _session.SignIn();

        _selected.Style = (Style)Application.Current.Resources["BbCaptionTextStyle"];
        AutomationProperties.SetLiveSetting(_selected, AutomationLiveSetting.Polite);
        _markSelected = Button("mark_as_done_a68d26", "done", $"{_text("KeyShift")}+F", () => _session.MarkDone(_lessonList.Selected.Cast<CourseLessonRow>().ToArray()));
        _listSelected = Button("watchlist_c24fbf", "watchlist", "Ctrl+D", () => _session.AddToWatchlist(_lessonList.Selected.Cast<CourseLessonRow>().ToArray()));
        AutomationProperties.SetName(_listSelected, _text("add_to_watchlist_1611e5"));
        var none = Button("deselect_790f59", "none", "Esc", _lessonList.SelectedItems.Clear);
        var bar = Look.Row(8, null, _selected, Look.Line(8, _markSelected, _listSelected, none));
        (bar.MinHeight, bar.Padding) = (48, new Thickness(Look.PaneInset, 0, Look.PaneInset, 0));
        _selection.Child = bar;
        AutomationProperties.SetAutomationId(bar, "course.lessons.selection");

        _addLesson = new Button
        {
            Content = new FontIcon { Glyph = "\uE710", FontSize = (double)Application.Current.Resources["BbTypeCaptionSize"] }, Width = 32, Height = 32, Padding = new Thickness(0), Margin = new Thickness(0, 0, -10, 0), // the sign ends where the rows end
            Style = (Style)Application.Current.Resources["SubtleButtonStyle"], // it follows the theme by itself
        };
        AutomationProperties.SetName(_addLesson, _text("add_a_lesson_with_a_webex_link_6b215e"));
        AutomationProperties.SetAutomationId(_addLesson, "course.lessons.add");
        _addLesson.Click += (_, _) => add();
        ToolTipService.SetToolTip(_addLesson, $"{_text("add_a_lesson_with_a_webex_link_6b215e")} (Ctrl+N)");
        return _addLesson;

        Button Button(string key, string id, string keys, Action click)
        {
            var button = new Button { Content = _text(key) };
            AutomationProperties.SetAutomationId(button, $"course.lessons.selection.{id}");
            ToolTipService.SetToolTip(button, $"{_text(key)} ({keys})");
            button.Click += (_, _) => click();
            return button;
        }
    }

    private void DrawLessonBars(CoursePage page)
    {
        _addLesson.IsEnabled = page.CanAddLesson;
        Say(_lessonNotice, page.LessonsNotice);
        Say(_lessonProblem, page.LessonsProblem);
        _lessonNotice.ActionButton = page.NeedsSignIn ? _signIn : null;
        _lessonNotice.Content = page.IsSigningIn ? new ProgressBar { IsIndeterminate = true, Margin = new Thickness(0, 0, 16, 16) } : null;
        _lessonBars.Visibility = page.LessonsNotice is null && page.LessonsProblem is null ? Visibility.Collapsed : Visibility.Visible;

        static void Say(InfoBar bar, string? message) => (bar.IsOpen, bar.Message, bar.Visibility) = (message is not null, message ?? "", message is null ? Visibility.Collapsed : Visibility.Visible);
    }

    /// <summary>One selected lesson is where the keyboard is; from two on they have a bar.</summary>
    private void DrawSelection(bool redraw)
    {
        var rows = _lessonList.Selected.Cast<CourseLessonRow>().ToArray();
        _selection.Visibility = rows.Length < 2 ? Visibility.Collapsed : Visibility.Visible;
        if (redraw || _selection.Background is null) (_selection.Background, _selection.BorderBrush, _selected.Foreground) = (_look.Brush("Fill"), _look.Brush("Hairline"), _look.Brush("Label"));
        if (rows.Length < 2) return;
        _selected.Text = string.Format(CultureInfo.CurrentCulture, _text("lessons_selected_a7838a"), rows.Length);
        _markSelected.IsEnabled = rows.Any(row => row is { CanCheck: true, IsDone: false });
        _listSelected.IsEnabled = rows.Any(row => !row.InWatchlist);
    }

    internal MenuFlyout LessonMenu(CourseLessonRow lesson)
    {
        var rows = Chosen(lesson);
        var menu = new MenuFlyout();
        if (rows.Length > 1)
        {
            Add("mark_as_done_a68d26", "\uE73E", rows.Any(row => row is { CanCheck: true, IsDone: false }), () => _session.MarkDone(rows), $"{_text("KeyShift")}+F");
            Add("add_to_watchlist_1611e5", Bookmark, rows.Any(row => !row.InWatchlist), () => _session.AddToWatchlist(rows), "Ctrl+D");
        }
        else
        {
            Add("play_15ccab", "\uE768", lesson.CanPlay, () => _session.Play(lesson), _text("KeyEnter"));
            Add("open_in_browser_a1ce19", "\uE774", lesson.CanPlay, () => _session.Link(lesson, copies: false), "");
            Add("copy_link_120a67", "\uE71B", lesson.CanPlay, () => _session.Link(lesson, copies: true), "");
            menu.Items.Add(new MenuFlyoutSeparator());
            if (lesson.HasCheckbox) Add(lesson.IsDone ? "mark_as_to_do_220f3d" : "mark_as_done_fa58b8", "\uE73E", lesson.CanCheck, () => _session.Tick(lesson), $"{_text("KeyShift")}+F");
            Add(lesson.InWatchlist ? "remove_from_watchlist_5cc2b2" : "add_to_watchlist_1611e5", lesson.InWatchlist ? "\uE77A" : Bookmark, true, () => _session.Watch(lesson), "Ctrl+D");
            if (lesson.IsAdded) Add("delete_lesson_27d2d4", "\uE74D", _shown?.CanAddLesson == true, () => _session.AskDelete(lesson), "");
        }
        menu.Items.Add(new MenuFlyoutSeparator());
        foreach (var (key, oldest) in new[] { ("newest_first_8f020a", false), ("oldest_first_c44083", true) })
        {
            var item = new ChoiceItem { Text = _text(key), GroupName = "sort", IsChecked = _shown?.OldestFirst == oldest };
            item.Click += (_, _) => _session.SortLessons(oldest);
            menu.Items.Add(item);
        }
        return menu;

        void Add(string key, string glyph, bool enabled, Action click, string keys)
        {
            var item = new MenuFlyoutItem { Text = _text(key), Icon = glyph == Bookmark ? ShellIcons.Bookmark() : new FontIcon { Glyph = glyph }, IsEnabled = enabled, KeyboardAcceleratorTextOverride = keys };
            item.Click += (_, _) => click();
            menu.Items.Add(item);
        }
    }

    private bool PressLesson(object data, VirtualKey key, VirtualKeyModifiers modifiers)
    {
        var lesson = (CourseLessonRow)data;
        var rows = Chosen(lesson);
        switch (key, modifiers)
        {
            case (VirtualKey.F, VirtualKeyModifiers.Shift):
                if (rows.Length > 1) _session.MarkDone(rows);
                else _session.Tick(lesson);
                return true;
            case (VirtualKey.D, VirtualKeyModifiers.Control):
                if (rows.Length > 1) _session.AddToWatchlist(rows);
                else _session.Watch(lesson);
                return true;
            case (VirtualKey.Escape, VirtualKeyModifiers.None) when rows.Length > 1:
                _lessonList.SelectedItems.Clear();
                return true;
            default: return false;
        }
    }
}
