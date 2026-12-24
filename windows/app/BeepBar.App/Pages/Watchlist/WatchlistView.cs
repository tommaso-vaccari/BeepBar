using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;

namespace BeepBar.App;

/// <summary>The page «Watchlist» (#490): the lessons to watch from all the courses, by group.</summary>
internal sealed partial class WatchlistView : UserControl
{
    private const double Gap = 12, HeaderHeight = 54, RowHeight = 52, GroupHeight = 34;

    private readonly WatchlistSession _session;
    private readonly Func<string, string> _text;
    private readonly TextBlock _title = new(), _note = new() { TextTrimming = TextTrimming.CharacterEllipsis };
    private readonly Button _add;
    private readonly InfoBar _notice = new() { IsClosable = false, Severity = InfoBarSeverity.Informational, Margin = new Thickness(0, 0, 0, Gap) };
    private readonly InfoBar _problem = new() { IsClosable = false, Severity = InfoBarSeverity.Warning, Margin = new Thickness(0, 0, 0, Gap) };
    private readonly Button _signIn;
    private readonly ContentControl _empty = new() { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch };
    private readonly CourseList _list;
    private readonly Border _pane = new() { CornerRadius = Look.Radius, BorderThickness = new Thickness(1) };
    private readonly Toast _toast;
    private Look _look;
    private WatchlistPage? _shown;
    private bool _opened;

    /// <param name="add">Asks for the link of a lesson to add.</param>
    public WatchlistView(WatchlistSession session, Func<string, string> text, Action add)
    {
        (_session, _text, _look) = (session, text, Look.Of(this));
        (_title.Text, _title.Style) = (text("watchlist_c24fbf"), (Style)Application.Current.Resources["BbSubtitleTextStyle"]);
        (_note.Text, _note.Style) = (text("the_lessons_you_want_to_watch_from_all_your_cour_95523b"), (Style)Application.Current.Resources["BbCaptionTextStyle"]);
        AutomationProperties.SetHeadingLevel(_title, AutomationHeadingLevel.Level2);
        _add = new Button { Content = Look.Line(8, new FontIcon { Glyph = "\uE710", FontSize = 12 }, new TextBlock { Text = text("from_webex_link_2c8b48") }) };
        AutomationProperties.SetName(_add, text("add_from_webex_link_6ca650"));
        AutomationProperties.SetAutomationId(_add, "watchlist.add");
        ToolTipService.SetToolTip(_add, $"{text("add_a_lesson_with_a_webex_link_6b215e")} (Ctrl+N)");
        _add.Click += (_, _) => add();
        _signIn = new Button { Content = text("sign_in_with_polimi_569c1c") };
        AutomationProperties.SetAutomationId(_signIn, "watchlist.signIn");
        _signIn.Click += (_, _) => session.SignIn();
        AutomationProperties.SetAutomationId(_notice, "watchlist.notice");
        AutomationProperties.SetAutomationId(_problem, "watchlist.problem");

        _list = new CourseList("watchlist.list", _title.Text, row => Row((WatchlistRow)row)) { SelectionMode = ListViewSelectionMode.Single, Menu = Menu, Press = Press };
        _list.Clicked += row => { if (row is WatchlistRow { Id: null } group) _session.Fold(group); };
        _list.DoubleClicked += row => _session.Play((WatchlistRow)row);
        _list.Entered += row =>
        {
            if (row is WatchlistRow { Id: null } group) _session.Fold(group);
            else _session.Play((WatchlistRow)row);
        };
        _toast = new Toast("watchlist.toast", _list, session.ForgetToast);

        var header = Look.Row(10, _title, _note, _add);
        (header.MinHeight, header.Padding) = (HeaderHeight, new Thickness(19, 0, 15, 0));
        Grid.SetRow(_list, 1);
        Grid.SetRow(_empty, 1);
        _pane.Child = new Grid { RowDefinitions = { new() { Height = GridLength.Auto }, new() }, Children = { header, _list, _empty } };
        AutomationProperties.SetAutomationId(_pane, "watchlist");
        var page = new Grid { Margin = new Thickness(20, 4, 20, 20), RowDefinitions = { new() { Height = GridLength.Auto }, new() { Height = GridLength.Auto }, new() } };
        foreach (var part in new FrameworkElement[] { _notice, _problem, _pane })
        {
            Grid.SetRow(part, page.Children.Count);
            page.Children.Add(part);
        }
        Content = new Grid { Children = { page, _toast } };

        var undo = new KeyboardAccelerator { Key = VirtualKey.Z, Modifiers = VirtualKeyModifiers.Control };
        undo.Invoked += (_, e) =>
        {
            if (VisualTreeHelper.GetOpenPopupsForXamlRoot(XamlRoot).Any(popup => popup.Child is ContentDialog)) return;
            e.Handled = true;
            _session.Undo();
        };
        KeyboardAccelerators.Add(undo);
        KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        ActualThemeChanged += (_, _) => { if (_opened) Draw(_shown!, redraw: true); };
        // Not here: only a page that is in the window knows the window's theme, and would draw everything twice.
        Loading += (_, _) =>
        {
            if (_opened) return;
            _opened = true;
            session.Open(page => Draw(page, redraw: _shown is null));
        };
    }

    private void Draw(WatchlistPage page, bool redraw)
    {
        var before = _shown;
        _shown = page;
        if (redraw)
        {
            _look = Look.Of(this);
            (_pane.Background, _pane.BorderBrush) = (_look.Brush("Surface"), _look.Brush("Hairline"));
            (_title.Foreground, _note.Foreground) = (_look.Brush("Label"), _look.Brush("Secondary"));
        }
        _add.IsEnabled = page.CanAdd;
        Say(_notice, page.Notice);
        Say(_problem, page.Problem);
        _notice.ActionButton = page.NeedsSignIn ? _signIn : null;
        _notice.Content = page.IsSigningIn ? new ProgressBar { IsIndeterminate = true, Margin = new Thickness(0, 0, 16, 16) } : null;
        if (redraw || !before!.Rows.Equals(page.Rows)) _list.Show(Rows(page), redraw, _session.IsActive);
        if (redraw || before!.Empty != page.Empty) _empty.Content = page.Empty is { } empty ? Empty(empty) : null;
        _empty.Visibility = page.Empty is null ? Visibility.Collapsed : Visibility.Visible;
        if (redraw || before!.Toast != page.Toast)
            _toast.Show(_look, new Windows.UI.ViewManagement.UISettings().TextScaleFactor, page.Toast, "\uE73E", (_text("undo_524dfc"), _session.Undo), before?.Toast != page.Toast);

        static void Say(InfoBar bar, string? message) => (bar.IsOpen, bar.Message, bar.Visibility) = (message is not null, message ?? "", message is null ? Visibility.Collapsed : Visibility.Visible);
    }

    private List<CourseList.Row> Rows(WatchlistPage page)
    {
        var rows = new List<CourseList.Row>(page.Rows.Count);
        int groups = 0;
        foreach (var row in page.Rows)
            rows.Add(row.Id is { } id
                ? new($"lesson {id}", $"watchlist.row[{rows.Count - groups}]", row, Said(row.Title, row.Course, row.IsDone ? _text("done_e41fd4") : null, row.Detail, row.Amount))
                : new($"group {row.Group}", $"watchlist.group[{groups++}]", row, Said(row.Title, row.Amount, _text(row.IsOpen ? "CourseFolderOpen" : "CourseFolderClosed"))));
        return rows;

        static string Said(params string?[] parts) => string.Join(", ", parts.Where(part => !string.IsNullOrEmpty(part)));
    }

    private FrameworkElement Row(WatchlistRow row)
    {
        if (row.Id is null)
        {
            var group = Look.Row(6, null, Look.Line(6, _look.Text(row.Title, "CaptionStrong", "Secondary"), row.IsOpen ? null : Look.Icon("\uE76C", 9, _look.Brush("Secondary"))), _look.Text(row.Amount, "Caption", "Secondary"));
            (group.MinHeight, group.Padding) = (GroupHeight, new Thickness(8, 8, 8, 0));
            return group;
        }
        var check = new CheckBox { IsChecked = row.IsDone, IsEnabled = row.CanCheck, Opacity = row.HasCheckbox ? 1 : 0, MinWidth = 0, MinHeight = 32, Width = 32, Padding = new Thickness(0), Margin = new Thickness(6, 0, -8, 0) };
        AutomationProperties.SetName(check, row.IsDone ? $"{_text("mark_as_to_do_220f3d")}: {row.Title}" : string.Format(System.Globalization.CultureInfo.CurrentCulture, _text("mark_as_done_aa72a0"), row.Title));
        AutomationProperties.SetAutomationId(check, "watchlist.check");
        ToolTipService.SetToolTip(check, _text(row.IsDone ? "mark_as_to_do_220f3d" : "mark_as_done_fa58b8"));
        check.Click += (_, _) =>
        {
            check.IsChecked = row.IsDone; // the engine decides, and may refuse
            _session.Tick(row);
        };
        var pill = row.Hue is { } hue ? _look.CoursePill(row.Course, hue) : _look.Pill(row.Course, _look.Brush("Fill2"), _look.Brush("Secondary"));
        Grid? track = null;
        if (row is { Progress: { } share, Hue: { } colour })
        {
            track = _look.Track(share, _look.Course(colour), 4);
            (track.Width, track.VerticalAlignment) = (44, VerticalAlignment.Center);
        }
        var line = Look.Row(Gap, Look.Line(Gap, check, pill),
            new StackPanel { Children = { _look.Text(row.Title, "BodyStrong", row.IsDone ? "Secondary" : "Label"), _look.Text(row.Detail, "Caption", "Secondary") } },
            Look.Line(Gap, track, row.Amount.Length > 0 ? _look.Text(row.Amount, "Caption", "Secondary") : null));
        (line.MinHeight, line.Padding) = (RowHeight, new Thickness(8, 0, 8, 0));
        ToolTipService.SetToolTip(line, row.Title);
        return line;
    }

    internal MenuFlyout? Menu(object data)
    {
        var row = (WatchlistRow)data;
        var menu = new MenuFlyout();
        if (row.Id is null)
        {
            foreach (var (key, oldest) in new[] { ("newest_first_8f020a", false), ("oldest_first_c44083", true) })
            {
                var item = new RadioMenuFlyoutItem { Text = _text(key), GroupName = "sort", IsChecked = _session.OldestFirst == oldest };
                item.Click += (_, _) => _session.Sort(oldest);
                menu.Items.Add(item);
            }
            return menu;
        }
        bool canEdit = _shown?.CanEdit == true;
        Add("play_15ccab", "\uE768", row.CanPlay, () => _session.Play(row));
        menu.Items.Add(new MenuFlyoutSeparator());
        if (row.HasCheckbox) Add(row.IsDone ? "mark_as_to_do_220f3d" : "mark_as_done_fa58b8", "\uE73E", row.CanCheck, () => _session.Tick(row));
        if (row.CanLeave) Add("remove_from_watchlist_5cc2b2", "\uE77A", canEdit, () => _session.Remove(row));
        if (row.IsLinked) Add("delete_lesson_27d2d4", "\uE74D", canEdit, () => _session.AskDelete(row));
        return menu;

        void Add(string key, string glyph, bool enabled, Action click)
        {
            var item = new MenuFlyoutItem { Text = _text(key), Icon = new FontIcon { Glyph = glyph }, IsEnabled = enabled };
            item.Click += (_, _) => click();
            menu.Items.Add(item);
        }
    }

    private bool Press(object data, VirtualKey key, VirtualKeyModifiers modifiers)
    {
        var row = (WatchlistRow)data;
        switch (key, modifiers)
        {
            case (VirtualKey.Space, VirtualKeyModifiers.None) when row.Id is null: _session.Fold(row); return true;
            case (VirtualKey.F, VirtualKeyModifiers.Shift): _session.Tick(row); return true;
            case (VirtualKey.Delete, VirtualKeyModifiers.None) or (VirtualKey.D, VirtualKeyModifiers.Control): _session.Remove(row); return true;
            default: return false;
        }
    }

    private StackPanel Empty(CourseEmpty empty)
    {
        var (title, sentence) = (_look.Text(empty.Title, "BodyStrong"), _look.Text(empty.Sentence ?? "", "Caption", "Secondary"));
        foreach (var text in new[] { title, sentence }) (text.TextWrapping, text.TextAlignment, text.TextTrimming) = (TextWrapping.Wrap, TextAlignment.Center, TextTrimming.None);
        return new StackPanel { Spacing = 6, MaxWidth = 340, Padding = new Thickness(20), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Children = { title, sentence } };
    }
}
