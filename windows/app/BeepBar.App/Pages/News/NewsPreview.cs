#if DEBUG
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;

namespace BeepBar.App;

internal sealed partial class HomePreview
{
    private enum NewsFilter { All, Lessons, Files, Choices }

    private sealed record NewsEntry(long CourseId, string Name, string Detail, string Time, bool IsYesterday, bool IsLesson,
        string StatusKey = "new_373317");
    private sealed record ChoiceOption(string LabelKey, string Detail, bool NeedsConfirmation = false);
    private sealed record PendingChoice(string Id, long CourseId, string File, string Folder, string Explanation, ChoiceOption[] Options);

    // Board values from WinNews.dc.html, in the same order as the macOS NewsSample.
    private static readonly NewsEntry[] NewsEntries =
    [
        new(101, "Lecture 24 - Graph neural networks.pdf", "Slide", "9:58", false, false),
        new(101, "Problem set 9.pdf", "Problem set", "10:41", false, false),
        new(102, "Lab 08 - MPI collectives.pdf", "Laboratori", "9:30", false, false),
        new(104, "Lecture 16 - Navier-Stokes.pdf", "Slide", "8:12", false, false),
        new(101, "Lezione 24 · Graph neural networks", "mar 1 dic · 1 h 36", "", true, true, "new_lesson_6fb37f"),
        new(101, "Lecture 15 - Gradient descent.pdf", "Slide", "17:05", true, false, "kept_your_copy_36e3df"),
        new(101, "Lab 07 - Autodiff.ipynb", "Esercitazioni", "18:20", true, false),
        new(101, "Exam 2025-06-16.pdf", "Esami", "17:05", true, false),
        new(102, "Lezione 20 · Testing and CI", "lun 30 nov · 1 h 44", "", true, true, "new_lesson_6fb37f"),
        new(104, "Lezione 16 · Navier–Stokes", "lun 30 nov · 1 h 44", "", true, true, "new_lesson_6fb37f"),
    ];

    private static readonly PendingChoice[] PendingChoices =
    [
        new("conflict-00000000-0000-0000-0000-000000000101", 101, "Homework 3.ipynb", "I tuoi file",
            "L’hai modificato sul PC e su WeBeep è arrivata una nuova versione.",
            [new("keep_mine_6abec4", "La versione di WeBeep non viene scaricata"), new("use_remote_fe666c", "La tua copia va nel Cestino", true)]),
        new("change-00000000-0000-0000-0000-000000000102", 101, "Exam rules 2025.pdf", "Esami",
            "È stato tolto da WeBeep. La copia sul PC c’è ancora.",
            [new("keep_0b7ec8", "Resta nella cartella, non più sincronizzato"), new("move_to_the_trash_e8c9c4", "Puoi recuperarlo dal Cestino", true)]),
        new("change-00000000-0000-0000-0000-000000000103", 102, "Lecture 08 - Stencils.pdf", "Slide",
            "Su WeBeep ora è in «Archivio». La tua copia ha delle note, quindi non l’ho spostata.",
            [new("move_my_version_14cfed", "In Archivio, con le tue note"), new("leave_it_here_e16a63", "Resta in Slide")]),
    ];

    private readonly StackPanel newsPage;
    private readonly Grid newsCards = new() { ColumnSpacing = 12 };
    private readonly StackPanel newsRows = new();
    private readonly Dictionary<NewsFilter, ToggleButton> newsFilters = new();
    private readonly Dictionary<string, int> previewChoices = new(StringComparer.Ordinal);
    private NewsFilter newsFilter;
    private bool updatingNewsTabs;
    private bool choiceDialogOpen;

    // Keep the board's single-line header until its two sides no longer fit.
    private static Grid ResponsiveHeader(FrameworkElement leading, FrameworkElement trailing, double breakpoint, double gap)
    {
        var grid = new Grid { ColumnSpacing = gap };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.Children.Add(leading);
        grid.Children.Add(trailing);
        Grid.SetColumn(trailing, 1);
        grid.SizeChanged += (_, e) =>
        {
            bool stacked = e.NewSize.Width < breakpoint;
            grid.ColumnSpacing = stacked ? 0 : gap;
            grid.RowSpacing = stacked ? 6 : 0;
            grid.ColumnDefinitions[1].Width = stacked ? new GridLength(0) : GridLength.Auto;
            Grid.SetColumn(trailing, stacked ? 0 : 1);
            Grid.SetRow(trailing, stacked ? 1 : 0);
        };
        return grid;
    }

    private void ArrangeNewsCards(double width)
    {
        int count = newsCards.Children.Count;
        if (count == 0) return;
        int columns = Math.Min(count, Math.Clamp((int)((width + 12) / 252), 1, 3));
        int rows = (count + columns - 1) / columns;
        if (newsCards.ColumnDefinitions.Count != columns || newsCards.RowDefinitions.Count != rows)
        {
            newsCards.ColumnDefinitions.Clear();
            newsCards.RowDefinitions.Clear();
            for (int i = 0; i < columns; i++) newsCards.ColumnDefinitions.Add(new ColumnDefinition());
            for (int i = 0; i < rows; i++) newsCards.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        }
        newsCards.RowSpacing = 12;
        for (int i = 0; i < count; i++)
        {
            var card = (FrameworkElement)newsCards.Children[i];
            Grid.SetColumn(card, i % columns);
            Grid.SetRow(card, i / columns);
        }
    }

    private StackPanel BuildNewsPage()
    {
        var page = new StackPanel { Spacing = 16 };
        var tabs = new Grid { ColumnSpacing = 2, Padding = new Thickness(3),
            Background = Brush("BbFill2Brush"), CornerRadius = Radius, HorizontalAlignment = HorizontalAlignment.Left };
        for (int i = 0; i < 4; i++) tabs.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        for (int i = 0; i < 2; i++) tabs.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        int tabIndex = 0;
        AutomationProperties.SetAutomationId(tabs, "news.filter");
        foreach (var filter in Enum.GetValues<NewsFilter>())
        {
            var tab = new ToggleButton { MinHeight = 28, Padding = new Thickness(12, 3, 12, 3), BorderBrush = clear };
            tab.Click += (_, _) => { if (!updatingNewsTabs) ChangeNewsFilter(filter); };
            newsFilters[filter] = tab;
            Grid.SetColumn(tab, tabIndex++);
            tabs.Children.Add(tab);
        }
        page.SizeChanged += (_, e) =>
        {
            bool wrap = e.NewSize.Width < 400;
            for (int i = 0; i < tabs.Children.Count; i++)
            {
                var tab = (FrameworkElement)tabs.Children[i];
                Grid.SetColumn(tab, wrap ? i % 2 : i);
                Grid.SetRow(tab, wrap ? i / 2 : 0);
            }
        };
        TextBlock? syncLabel = null;
        if (fixture.LastSync is not null)
        {
            var sync = Text(Format("last_sync_today_at_7f54b7", fixture.LastSync), "BbCaptionTextStyle", secondary: true);
            sync.VerticalAlignment = VerticalAlignment.Center;
            syncLabel = sync;
        }
        page.Children.Add(syncLabel is null ? tabs : ResponsiveHeader(tabs, syncLabel, 520, 12));
        newsCards.SizeChanged += (_, e) => ArrangeNewsCards(e.NewSize.Width);
        page.Children.Add(newsCards);
        page.Children.Add(Surface(newsRows, "news.list"));
        return page;
    }

    private void ChangeNewsFilter(NewsFilter value)
    {
        newsFilter = value;
        RenderNews();
    }

    private void RenderNews()
    {
        secondaryPage.Content = newsPage;
        int unresolved = PendingChoices.Length - previewChoices.Count;
        resultsTitle.Text = $"{Count("since_the_last_sync_3bfdfd", fixture.NewsCount ?? NewsEntries.Length)} · {unresolved} {S("to_resolve_64ceef").ToLower(culture)}";
        updatingNewsTabs = true;
        try
        {
            Tab(NewsFilter.All, "all_cdafc0");
            Tab(NewsFilter.Lessons, "lessons_fd7e5a", NewsEntries.Count(e => e.IsLesson));
            Tab(NewsFilter.Files, "files_b9bd97", NewsEntries.Count(e => !e.IsLesson && e.StatusKey != "kept_your_copy_36e3df"));
            Tab(NewsFilter.Choices, "to_resolve_64ceef", unresolved, warning: true);
        }
        finally { updatingNewsTabs = false; }

        newsCards.Children.Clear();
        newsCards.ColumnDefinitions.Clear();
        if (newsFilter is NewsFilter.All or NewsFilter.Choices)
        {
            foreach (var choice in PendingChoices.Where(c => !previewChoices.ContainsKey(c.Id) && Matches(c.File, c.Folder, CourseName(c.CourseId))))
            {
                var card = ChoiceCard(choice, newsCards.Children.Count);
                newsCards.Children.Add(card);
            }
        }
        newsCards.Visibility = newsCards.Children.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        ArrangeNewsCards(newsCards.ActualWidth);

        var list = (Border)newsPage.Children[2];
        list.Visibility = newsFilter == NewsFilter.Choices && newsCards.Children.Count > 0 ? Visibility.Collapsed : Visibility.Visible;
        newsRows.Children.Clear();
        if (newsFilter == NewsFilter.Choices)
        {
            newsRows.Children.Add(Text(S(unresolved == 0 ? "nothing_to_resolve_c42dda" : "no_results_769bd0"), "BbBodyTextStyle", secondary: true));
            return;
        }

        var entries = NewsEntries.Where(entry => Matches(entry.Name, entry.Detail, CourseName(entry.CourseId)) &&
            (newsFilter == NewsFilter.All || entry.IsLesson == (newsFilter == NewsFilter.Lessons)));
        int index = 0;
        foreach (var day in entries.GroupBy(entry => entry.IsYesterday))
        {
            string dayText = S(day.Key ? "yesterday_0f9563" : "today_4ca2ca");
            newsRows.Children.Add(SectionLabel(dayText, day.Count()));
            foreach (var entry in day)
            {
                var leading = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
                leading.Children.Add(new SymbolIcon(entry.IsLesson ? Symbol.Video : Symbol.Document));
                leading.Children.Add(CourseChip(entry.CourseId));
                var trailing = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
                bool kept = entry.StatusKey == "kept_your_copy_36e3df";
                trailing.Children.Add(Badge(S(entry.StatusKey), kept ? "BbFill2Brush" : "BbNewBackgroundBrush", kept ? "BbSecondaryBrush" : "BbNewInkBrush"));
                trailing.Children.Add(Text($"{dayText.ToLower(culture)} {entry.Time}".TrimEnd(), "BbCaptionTextStyle", secondary: true));
                var row = Row(leading, entry.Name, entry.Detail, trailing, rowHeight: 50);
                AutomationProperties.SetAutomationId(row, $"news.list.row[{index++}]");
                newsRows.Children.Add(row);
            }
        }
        ShowEmpty(newsRows, "no_results_769bd0");
    }

    private void Tab(NewsFilter filter, string key, int? count = null, bool warning = false)
    {
        var button = newsFilters[filter];
        button.IsChecked = newsFilter == filter;
        button.Background = newsFilter == filter ? SelectedSegment : clear;
        var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        content.Children.Add(Text(S(key), "BbBodyStrongTextStyle"));
        if (count is int value)
            content.Children.Add(Badge(value.ToString(culture), warning ? "BbWarnBackgroundBrush" : "BbNewBackgroundBrush",
                warning ? "BbWarnInkBrush" : "BbNewInkBrush"));
        button.Content = content;
        AutomationProperties.SetName(button, S(key));
    }

    private Border ChoiceCard(PendingChoice choice, int index)
    {
        var content = new StackPanel { Spacing = 9 };
        content.Children.Add(Row(new SymbolIcon(Symbol.Document), choice.File, $"{CourseName(choice.CourseId)} · {choice.Folder}"));
        var message = Text(choice.Explanation, "BbBodyTextStyle", secondary: true);
        message.TextWrapping = TextWrapping.Wrap;
        content.Children.Add(message);
        for (int i = 0; i < choice.Options.Length; i++)
        {
            int option = i;
            var action = choice.Options[i];
            bool primary = i == 0;
            var words = new StackPanel { Spacing = 3 };
            words.Children.Add(Text(S(action.LabelKey), "BbBodyStrongTextStyle", color: primary ? "BbOnAccentBrush" : "BbLabelBrush"));
            var explanation = Text(action.Detail, "BbCaptionTextStyle", color: primary ? "BbOnAccentBrush" : "BbSecondaryBrush");
            explanation.TextWrapping = TextWrapping.Wrap;
            words.Children.Add(explanation);
            var button = new Button
            {
                Content = words, Background = Brush(primary ? "BbAccentBrush" : "BbSurface2Brush"),
                Padding = new Thickness(12, 8, 12, 8), HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
            };
            button.Click += async (_, _) => await ResolvePreviewChoice(choice, option);
            content.Children.Add(button);
        }
        return Surface(content, $"news.card[{index}]");
    }

    private async Task ResolvePreviewChoice(PendingChoice choice, int option)
    {
        if (choiceDialogOpen || previewChoices.ContainsKey(choice.Id)) return;
        var action = choice.Options[option];
        if (action.NeedsConfirmation)
        {
            choiceDialogOpen = true;
            try
            {
                var confirm = new ContentDialog
                {
                    XamlRoot = navigation.XamlRoot, Title = S(action.LabelKey), Content = choice.File,
                    PrimaryButtonText = S(action.LabelKey), CloseButtonText = S("cancel_60cfce"), DefaultButton = ContentDialogButton.Close,
                };
                if (await confirm.ShowAsync() != ContentDialogResult.Primary) return;
            }
            finally { choiceDialogOpen = false; }
        }
        // Only the explicit option is recorded. In a live build the host will send this ID and index to resolveChoice.
        previewChoices.Add(choice.Id, option);
        Render();
    }
}
#endif
