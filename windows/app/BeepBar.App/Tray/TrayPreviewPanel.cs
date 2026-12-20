#if DEBUG
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;

namespace BeepBar.App;

internal sealed partial class HomePreview
{
    private bool trayGrid;
    private long? expandedTrayCourse;
    private Action? refreshTrayLayout;

    private FrameworkElement BuildTrayPanel(Action<Action?> open, Action quit, Action? resize = null)
    {
        var root = new Grid { Background = Brush("BbAcrylicBrush"), RequestedTheme = navigation.RequestedTheme };
        AutomationProperties.SetAutomationId(root, "tray.panel");
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var status = TrayIcon(Symbol.Accept, "BbOkBrush", "BbOnAccentBrush", 24);
        var statusText = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        statusText.Children.Add(Text(S("up_to_date_3ccfe4"), "BbBodyStrongLargeTextStyle"));
        if (fixture.LastSync is not null)
            statusText.Children.Add(Text($"{fixture.LastSync} · {Format("new_files_4344f0", fixture.NewFilesTotal)}", "BbCaptionTextStyle", secondary: true));
        var header = TrayRow(status, statusText, TrayButton(Symbol.Sync, S("sync_now_875b23"), null, 36), 40);
        header.Margin = new Thickness(16, 16, 16, 12);
        AutomationProperties.SetAutomationId(header, "tray.header");
        root.Children.Add(header);

        var body = new StackPanel { Spacing = 12, Margin = new Thickness(16, 0, 16, 0) };
        var hero = new Border();
        body.Children.Add(hero);
        var list = new ToggleButton { Content = new SymbolIcon(Symbol.List), Width = 36, Height = 30 };
        var grid = new ToggleButton { Content = new SymbolIcon(Symbol.ViewAll), Width = 36, Height = 30 };
        AutomationProperties.SetName(list, S("list_ead496"));
        AutomationProperties.SetName(grid, S("grid_a1b9db"));
        AutomationProperties.SetAutomationId(list, "tray.layout.list");
        AutomationProperties.SetAutomationId(grid, "tray.layout.grid");
        var layouts = new StackPanel { Orientation = Orientation.Horizontal };
        AutomationProperties.SetAutomationId(layouts, "tray.viewToggle");
        layouts.Children.Add(list);
        layouts.Children.Add(grid);
        var courseLabel = new Grid { ColumnSpacing = 6, Margin = new Thickness(4, 0, 0, 0) };
        courseLabel.ColumnDefinitions.Add(new ColumnDefinition());
        courseLabel.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        courseLabel.Children.Add(Text(S("your_courses_29b1b1"), "BbBodyStrongTextStyle"));
        var summary = Text(Format("to_watch_h_99a75e", fixture.ToWatchTotal, fixture.HoursTotal), "BbCaptionTextStyle", secondary: true);
        summary.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(summary, 1);
        courseLabel.Children.Add(summary);
        courseLabel.SizeChanged += (_, e) => summary.Visibility = e.NewSize.Width >= 250 ? Visibility.Visible : Visibility.Collapsed;
        var coursesHeader = TrayRow(null, courseLabel, layouts, 32);
        AutomationProperties.SetAutomationId(coursesHeader, "tray.coursesHeader");
        body.Children.Add(coursesHeader);
        var rows = new StackPanel();
        bool narrowTiles = false;
        AutomationProperties.SetAutomationId(rows, "tray.courses");
        body.Children.Add(rows);

        var scroll = new ScrollViewer { Content = body, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        Grid.SetRow(scroll, 1);
        root.Children.Add(scroll);

        var openContent = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        openContent.Children.Add(new Image
        {
            Width = 24, Height = 24, Source = new BitmapImage(new Uri("ms-appx:///Assets/AppIcon/BeepBar.ico")),
        });
        openContent.Children.Add(Text(S("open_beepbar_769d77"), "BbBodyStrongTextStyle"));
        var openButton = new Button
        {
            Content = openContent, Height = 40, MinWidth = 141, Padding = new Thickness(6, 0, 8, 0),
            Background = new SolidColorBrush(Colors.Transparent), BorderThickness = new Thickness(0),
        };
        AutomationProperties.SetName(openButton, S("open_beepbar_769d77"));
        AutomationProperties.SetAutomationId(openButton, "tray.open");
        openButton.Click += (_, _) => open(() => Select(View.Home));
        var commands = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
        commands.Children.Add(TrayButton(Symbol.Folder, S("open_courses_folder_a23c9d"), null, 40));
        commands.Children.Add(TrayButton(Symbol.Setting, S("settings_456822"), () => open(ShowSettings), 40));
        commands.Children.Add(TrayButton(Symbol.Cancel, S("quit_beepbar_337fc3"), quit, 40));
        for (int i = 0; i < commands.Children.Count; i++)
            AutomationProperties.SetAutomationId(commands.Children[i], $"tray.tile[{i}]");
        var footer = new Border
        {
            Child = TrayRow(null, openButton, commands, 0),
            Height = 56,
            BorderThickness = new Thickness(0, 1, 0, 0),
            BorderBrush = Brush("BbHairlineBrush"),
            Background = Brush("BbFillBrush"),
            Padding = new Thickness(16, 0, 16, 0),
            Margin = new Thickness(0, 16, 0, 0),
        };
        AutomationProperties.SetAutomationId(footer, "tray.footer");
        Grid.SetRow(footer, 2);
        root.Children.Add(footer);

        void SetLayout()
        {
            list.IsChecked = !trayGrid;
            grid.IsChecked = trayGrid;
            RefreshCourses();
        }
        list.Click += (_, _) => { trayGrid = false; SetLayout(); };
        grid.Click += (_, _) => { trayGrid = true; SetLayout(); };
        refreshTrayLayout = SetLayout;
        rows.SizeChanged += (_, e) =>
        {
            bool newCompact = e.NewSize.Width is > 0 and < 300;
            if (narrowTiles == newCompact) return;
            narrowTiles = newCompact;
            if (trayGrid) RefreshCourses();
        };
        SetLayout();
        RefreshHero();
        return root;

        void RefreshHero() => hero.Child = TrayHero(open, RefreshHero);
        void RefreshCourses()
        {
            RenderTrayCourses(rows, open, RefreshCourses, RefreshHero, narrowTiles);
            resize?.Invoke();
        }
    }

    private Border TrayHero(Action<Action?> open, Action refresh)
    {
        var entry = watchlist.FirstOrDefault(e => e.Group == WatchlistGroup.Resume && !completedLessons.Contains(e.Id));
        var card = new Border { CornerRadius = Radius, Padding = new Thickness(16), MinHeight = 162 };
        AutomationProperties.SetAutomationId(card, "tray.next");
        if (entry?.CourseId is not long id || !courses.TryGetValue(id, out var course))
        {
            card.Background = Brush("BbOkBackgroundBrush");
            var message = new StackPanel { Spacing = 8 };
            string title = fixture.NewFilesTotal > 0 ? Format("new_files_4344f0", fixture.NewFilesTotal) : S("all_caught_up_9c24b6");
            message.Children.Add(Text(title, "BbSubtitleTextStyle"));
            if (fixture.NewFilesTotal > 0)
            {
                var news = new Button { Content = S("what_s_new_4e976d") };
                news.Click += (_, _) => open(() => Select(View.News));
                message.Children.Add(news);
            }
            card.Child = message;
            return card;
        }

        var courseColor = ((SolidColorBrush)Brush(CourseColor(course))).Color;
        var tint = new LinearGradientBrush { StartPoint = new(0, 1), EndPoint = new(1, 0) };
        var subtle = courseColor;
        subtle.A = 26;
        var strong = courseColor;
        strong.A = 87;
        tint.GradientStops.Add(new GradientStop { Offset = 0, Color = subtle });
        tint.GradientStops.Add(new GradientStop { Offset = 1, Color = strong });
        card.Background = tint;
        card.BorderThickness = new Thickness(1);
        card.BorderBrush = new SolidColorBrush(strong);
        card.Padding = new Thickness(15); // The design's 16 DIP inset includes its 1 DIP border.
        var headings = new StackPanel { Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        var eyebrow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        eyebrow.Children.Add(Text(S("resume_2f25ef"), "BbCaptionStrongTextStyle", secondary: true));
        var chip = Badge(course.ShortName, "BbFill2Brush", CourseColor(course));
        chip.Padding = new Thickness(6, 0, 6, 0);
        eyebrow.Children.Add(chip);
        headings.Children.Add(eyebrow);
        var titleText = Text(entry.Number is int n ? $"L{n} · {entry.Title}" : entry.Title, "BbHeadingTextStyle");
        titleText.MaxLines = 2;
        titleText.TextWrapping = TextWrapping.Wrap;
        headings.Children.Add(titleText);
        var resume = TrayButton(Symbol.Play, S("play_15ccab"), () => open(() => OpenSavedLecture(entry)), 48);
        AutomationProperties.SetAutomationId(resume, "tray.next.play");
        resume.CornerRadius = new CornerRadius(resume.Width / 2);
        resume.Background = Brush(CourseColor(course));
        resume.Foreground = Brush("BbOnAccentBrush");
        var heroBody = new StackPanel { Spacing = 12 };
        heroBody.Children.Add(TrayRow(TrayCourseArt(course, 56), headings, resume, 65));
        var progressFill = new Border
        {
            Background = Brush(CourseColor(course)), CornerRadius = Radius, HorizontalAlignment = HorizontalAlignment.Left,
        };
        var progress = new Border { Background = Brush("BbFill2Brush"), Height = 5, CornerRadius = Radius, Child = progressFill };
        progress.SizeChanged += (_, e) => progressFill.Width = e.NewSize.Width * (entry.Progress ?? 0) / 100;
        AutomationProperties.SetName(progress, $"{entry.Progress ?? 0}%");
        AutomationProperties.SetAutomationId(progress, "tray.next.progress");
        heroBody.Children.Add(progress);
        var done = new Button
        {
            Content = Text($"✓  {S("done_e41fd4")}", "BbBodyStrongTextStyle", color: "BbOkInkBrush"),
            Height = 36, MinWidth = 73.5, Background = Brush("BbOkBackgroundBrush"), BorderThickness = new Thickness(0),
        };
        AutomationProperties.SetName(done, S("done_e41fd4"));
        AutomationProperties.SetAutomationId(done, "tray.next.done");
        done.Click += (_, _) => { SetWatchlistDone(entry.Id, true); refresh(); };
        string remaining = entry.Remaining is int minutes ? $"{entry.Progress ?? 0}% · {Format("left_8e5ef6", $"{minutes} min")}" : string.Empty;
        heroBody.Children.Add(TrayRow(null, Text(remaining, "BbCaptionTextStyle", secondary: true), done, 36));
        card.Child = heroBody;
        return card;
    }

    private void SelectCourse(long id) => SelectNavigationItem(id);

    private Border TrayCourseArt(Course course, double size) => new()
    {
        Width = size, Height = size, CornerRadius = Radius, Background = Brush(CourseColor(course)),
        VerticalAlignment = VerticalAlignment.Center,
    };

    private Border TrayIcon(Symbol glyph, string background, string foreground, double size) => new()
    {
        Width = size, Height = size, CornerRadius = new CornerRadius(size / 2),
        Background = Brush(background), VerticalAlignment = VerticalAlignment.Center,
        Child = new SymbolIcon(glyph) { Foreground = Brush(foreground) },
    };

    private static Grid TrayRow(FrameworkElement? leading, FrameworkElement content, FrameworkElement? trailing, double height)
    {
        var row = new Grid { MinHeight = height, ColumnSpacing = 12 };
        if (leading is not null)
        {
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.Children.Add(leading);
        }
        Grid.SetColumn(content, row.ColumnDefinitions.Count);
        row.ColumnDefinitions.Add(new ColumnDefinition());
        content.VerticalAlignment = VerticalAlignment.Center;
        row.Children.Add(content);
        if (trailing is not null)
        {
            Grid.SetColumn(trailing, row.ColumnDefinitions.Count);
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            trailing.VerticalAlignment = VerticalAlignment.Center;
            row.Children.Add(trailing);
        }
        return row;
    }

    private static Button TrayButton(Symbol glyph, string name, Action? action, double size)
    {
        var button = new Button
        {
            Content = new SymbolIcon(glyph), Width = size, Height = size, Padding = new Thickness(0),
            IsEnabled = action is not null, BorderThickness = new Thickness(0), Background = new SolidColorBrush(Colors.Transparent),
        };
        if (action is not null) button.Click += (_, _) => action();
        AutomationProperties.SetName(button, name);
        ToolTipService.SetToolTip(button, name);
        return button;
    }
}
#endif
