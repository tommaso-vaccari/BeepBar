#if DEBUG
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace BeepBar.App;

internal sealed partial class HomePreview
{
    private enum WatchlistGroup { Resume, Queue, Link }

    private sealed record WatchlistEntry(string Id, long? CourseId, int? Number, string Title, DateOnly Date, int? Minutes,
        WatchlistGroup Group, int? Progress = null, int? Remaining = null);

    // WinWatchlist.dc.html: the preview uses the same courses, order and resume positions as the board.
    private readonly List<WatchlistEntry> watchlist =
    [
        new("l101-15", 101, 15, "Gradient descent and momentum", new(2026, 10, 29), 94, WatchlistGroup.Resume, 62, 36),
        new("l102-17", 102, 17, "MPI collective operations", new(2026, 11, 18), 104, WatchlistGroup.Resume, 38, 68),
        new("l103-21", 103, 21, "CUDA streams", new(2026, 11, 24), 91, WatchlistGroup.Queue),
        new("l104-8", 104, 8, "Mesh generation", new(2026, 11, 2), 105, WatchlistGroup.Queue),
        new("webex-seminar", 101, null, "Seminario: Scientific Machine Learning", new(2026, 11, 28), 72, WatchlistGroup.Link),
    ];
    private readonly StackPanel watchlistRows = new() { Spacing = 12 };
    private readonly Border watchlistPanel;
    private readonly HashSet<string> completedLessons = new(StringComparer.Ordinal);
    private WatchlistEntry? lastCompletedLesson;
    private bool watchlistDialogOpen;

    private Button AddWebexButton()
    {
        var button = new Button { Content = $"+ {S("from_webex_link_2c8b48")}", MinHeight = 32 };
        button.Click += async (_, _) => await AddWebexLesson();
        return button;
    }

    private Border BuildWatchlistPanel()
    {
        var content = new StackPanel { Spacing = 14 };
        var headings = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        headings.Children.Add(Text(S("watchlist_c24fbf"), "BbSubtitleTextStyle"));
        var description = Text(S("the_lessons_you_want_to_watch_from_all_your_cour_95523b"), "BbCaptionTextStyle", secondary: true);
        description.TextWrapping = TextWrapping.Wrap;
        headings.Children.Add(description);
        var add = AddWebexButton();
        add.HorizontalAlignment = HorizontalAlignment.Left;
        var header = ResponsiveHeader(headings, add, 650, 8);
        header.SizeChanged += (_, e) => headings.Orientation = e.NewSize.Width < 460 ? Orientation.Vertical : Orientation.Horizontal;
        content.Children.Add(header);
        content.Children.Add(watchlistRows);
        return Surface(content, "watchlist.list");
    }

    private void RenderWatchlist()
    {
        secondaryPage.Content = watchlistPanel;
        var remaining = watchlist.Where(entry => !completedLessons.Contains(entry.Id)).ToArray();
        resultsTitle.Text = Count("lessons_52d306", remaining.Length);
        watchlistRows.Children.Clear();
        if (lastCompletedLesson is { } finished)
        {
            var undo = new Button { Content = S("undo_524dfc") };
            undo.Click += (_, _) => SetWatchlistDone(finished.Id, false);
            watchlistRows.Children.Add(new InfoBar { IsOpen = true, IsClosable = false, Message = finished.Title, ActionButton = undo });
        }

        var matching = remaining.Where(e => Matches(e.Title, e.CourseId is long courseId ? CourseName(courseId) : string.Empty));
        int index = 0;
        foreach (var group in matching.GroupBy(e => e.Group).OrderBy(section => section.Key))
        {
            var rows = new StackPanel();
            string key = group.Key switch
            {
                WatchlistGroup.Resume => "continue_watching_3327f0",
                WatchlistGroup.Queue => "up_next_49e0e3",
                _ => "added_from_a_link_b21e2a",
            };
            rows.Children.Add(SectionLabel(S(key), group.Count()));
            foreach (var entry in group) rows.Children.Add(WatchlistRow(entry, index++));
            watchlistRows.Children.Add(rows);
        }

        if (index == 0)
            watchlistRows.Children.Add(Text(S(filter.Length == 0 ? "your_watchlist_is_empty_6df499" : "no_results_769bd0"), "BbBodyTextStyle", secondary: true));
    }

    private Grid WatchlistRow(WatchlistEntry entry, int index)
    {
        var leading = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        var check = new CheckBox { MinWidth = 0, Padding = new Thickness(), VerticalAlignment = VerticalAlignment.Center };
        AutomationProperties.SetName(check, entry.Title);
        check.Checked += (_, _) => SetWatchlistDone(entry.Id, true);
        leading.Children.Add(check);
        if (entry.CourseId is long id) leading.Children.Add(CourseChip(id));
        else leading.Children.Add(new SymbolIcon(Symbol.Link) { Width = 52 });

        var trailing = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        if (entry.Progress is int progress && entry.CourseId is long colorId && courses.TryGetValue(colorId, out var course))
        {
            // The board uses a static position indicator, so a first-frame capture shows the
            // recorded position without waiting for the standard ProgressBar entrance animation.
            const double trackWidth = 44;
            var track = new Border
            {
                Width = trackWidth, Height = 4, Background = Brush("BbFill2Brush"), CornerRadius = Radius,
                VerticalAlignment = VerticalAlignment.Center,
                Child = new Border { Width = trackWidth * progress / 100.0, HorizontalAlignment = HorizontalAlignment.Left,
                    Background = Brush(CourseColor(course)), CornerRadius = Radius },
            };
            AutomationProperties.SetName(track, $"{progress}%");
            trailing.Children.Add(track);
        }
        if (entry.Remaining is int left)
            trailing.Children.Add(Text(Format("left_8e5ef6", left < 60 ? $"{left} min" : Duration(left)), "BbCaptionTextStyle", secondary: true));
        else if (entry.Minutes is int minutes)
            trailing.Children.Add(Text(Duration(minutes), "BbCaptionTextStyle", secondary: true));

        string title = entry.Number is int number ? $"{S("lesson_46a4df")} {number} · {entry.Title}" : entry.Title;
        string date = Day(entry.Date, "ddd d MMM");
        string detail = entry.Group == WatchlistGroup.Link ? S("added_from_a_webex_link_80eacb") + date : date;
        var row = Row(leading, title, detail, trailing, rowHeight: 50);
        if (entry.CourseId is not null && entry.Number is not null)
        {
            row.Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent);
            row.DoubleTapped += (_, _) => OpenSavedLecture(entry);
        }
        AutomationProperties.SetAutomationId(row, $"watchlist.row[{index}]");
        return row;
    }

    private void SetWatchlistDone(string id, bool done)
    {
        var entry = watchlist.First(lesson => lesson.Id == id);
        if (entry is { CourseId: long courseId, Number: int number }) courseLessonChanges[(courseId, number)] = done;
        if (done)
        {
            lastCompletedLesson = entry;
            completedLessons.Add(id);
        }
        else
        {
            completedLessons.Remove(id);
            lastCompletedLesson = null;
        }
        UpdateWatchlistBadge();
        Render();
        // The live host will forward this stable ID and desired watched state to recordings.
    }

    private void UpdateWatchlistBadge()
    {
        var item = navigation.MenuItems.OfType<NavigationViewItem>().First(node => Equals(node.Tag, View.Watchlist));
        int count = watchlist.Count - completedLessons.Count;
        item.InfoBadge = count > 0 ? new InfoBadge { Value = count } : null;
    }

    private async Task AddWebexLesson()
    {
        if (watchlistDialogOpen || navigation.XamlRoot is not { } xamlRoot) return;
        var url = new TextBox { Header = S("webex_link_b0332f") };
        var title = new TextBox { Header = S("title_244663") };
        var fields = new StackPanel { Spacing = 12 };
        fields.Children.Add(url);
        fields.Children.Add(title);
        var dialog = new ContentDialog
        {
            XamlRoot = xamlRoot, Title = S("add_a_lesson_from_a_webex_link_f96cce"), Content = fields,
            PrimaryButtonText = S("add_f15a23"), CloseButtonText = S("cancel_60cfce"), IsPrimaryButtonEnabled = false,
        };
        url.TextChanged += (_, _) => dialog.IsPrimaryButtonEnabled = ValidWebexLink(url.Text);
        watchlistDialogOpen = true;
        try
        {
            if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
            var link = new Uri(url.Text.Trim());
            // Fixture mode stores display data only. Resolving the link belongs to the recordings engine.
            watchlist.Add(new WatchlistEntry(Guid.NewGuid().ToString(), null, null,
                string.IsNullOrWhiteSpace(title.Text) ? link.Host : title.Text.Trim(), fixture.Date ?? DateOnly.FromDateTime(DateTime.Today), null, WatchlistGroup.Link));
            UpdateWatchlistBadge();
            Select(View.Watchlist);
            RenderWatchlist();
        }
        finally { watchlistDialogOpen = false; }
    }

    private static bool ValidWebexLink(string value) => Uri.TryCreate(value.Trim(), UriKind.Absolute, out var url)
        && url.Scheme == Uri.UriSchemeHttps && string.IsNullOrEmpty(url.UserInfo)
        && (url.Host.Equals("webex.com", StringComparison.OrdinalIgnoreCase) || url.Host.EndsWith(".webex.com", StringComparison.OrdinalIgnoreCase));

    private Grid SectionLabel(string title, int count)
    {
        var header = new Grid { Padding = new Thickness(0, 7, 0, 3) };
        header.Children.Add(Text(title, "BbCaptionStrongTextStyle", secondary: true));
        var number = Text(count.ToString(culture), "BbCaptionStrongTextStyle", secondary: true);
        number.HorizontalAlignment = HorizontalAlignment.Right;
        header.Children.Add(number);
        return header;
    }
}
#endif
