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
    private Action? refreshTrayTheme;

    private FrameworkElement BuildTrayPanel(Action<Action?> open, Action quit, Action? resize = null)
    {
        var root = new Grid();
        UpdateBackground();
        AutomationProperties.SetAutomationId(root, "tray.panel");
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        root.Children.Add(BuildTrayHeader(root));

        var body = new StackPanel { Spacing = 12, Margin = new Thickness(16, 0, 16, 0) };
        var hero = new Border();
        body.Children.Add(hero);
        var list = new ToggleButton { Width = 32, Height = 24, Padding = new Thickness(0) };
        var grid = new ToggleButton { Width = 32, Height = 24, Padding = new Thickness(0) };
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
        var quitButton = TrayButton(Symbol.Cancel, S("quit_beepbar_337fc3"), quit, 40);
        quitButton.Content = TrayGlyph("power", 18, Brush("BbLabelBrush"));
        commands.Children.Add(quitButton);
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
            list.Background = Brush(trayGrid ? "BbFill2Brush" : "BbSurface2Brush");
            grid.Background = Brush(trayGrid ? "BbSurface2Brush" : "BbFill2Brush");
            list.BorderThickness = grid.BorderThickness = new Thickness(0);
            list.Content = TrayGlyph("list", 14, Brush(trayGrid ? "BbSecondaryBrush" : "BbLabelBrush"));
            grid.Content = TrayGlyph("grid", 14, Brush(trayGrid ? "BbLabelBrush" : "BbSecondaryBrush"));
            RefreshCourses();
        }
        list.Click += (_, _) => { trayGrid = false; SetLayout(); };
        grid.Click += (_, _) => { trayGrid = true; SetLayout(); };
        refreshTrayLayout = SetLayout;
        refreshTrayTheme = () =>
        {
            UpdateBackground();
            SetLayout();
            RefreshHero();
        };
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

        void UpdateBackground()
        {
            root.RequestedTheme = navigation.RequestedTheme;
            bool dark = root.RequestedTheme == ElementTheme.Dark;
            var acrylic = Brush("BbAcrylicBrush").Color;
            var tint = Brush("BbTint1Brush").Color;
            var background = new LinearGradientBrush { StartPoint = new(0, 0), EndPoint = new(0, 1) };
            background.GradientStops.Add(new GradientStop { Offset = 0, Color = Blend(acrylic, tint, dark ? .45 : .34) });
            background.GradientStops.Add(new GradientStop { Offset = dark ? .50 : .46, Color = acrylic });
            background.GradientStops.Add(new GradientStop { Offset = 1, Color = acrylic });
            root.Background = background;
        }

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
        resume.Foreground = WhitePlaybackGlyph;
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
        Child = glyph switch
        {
            Symbol.Accept => TrayGlyph("check", 14, WhitePlaybackGlyph),
            Symbol.Pause => TrayGlyph("pause", 14, Brush(foreground)),
            Symbol.Play => PreviewPlayGlyph(Brush(foreground)),
            _ => new SymbolIcon(glyph) { Foreground = Brush(foreground) },
        },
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

    private static FrameworkElement TrayGlyph(string name, double size, Brush ink)
    {
        string data = name switch
        {
            "power" => "M12 3 L12 12 M7 5 A9 9 0 1 0 17 5",
            "grid" => "M3 3 H10 V10 H3 Z M14 3 H21 V10 H14 Z M3 14 H10 V21 H3 Z M14 14 H21 V21 H14 Z",
            "list" => "M3 6 H5 M9 6 H21 M3 12 H5 M9 12 H21 M3 18 H5 M9 18 H21",
            "check" => "M5 12 L10 17 L19 7",
            "pause" => "M9 6 V18 M15 6 V18",
            _ => "M0 0",
        };
        var canvas = new Grid { Width = 24, Height = 24 };
        var path = (Microsoft.UI.Xaml.Shapes.Path)Microsoft.UI.Xaml.Markup.XamlReader.Load(
            $"<Path xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' Data='{data}' />");
        path.Stroke = ink;
        path.StrokeThickness = 1.8;
        path.StrokeStartLineCap = PenLineCap.Round;
        path.StrokeEndLineCap = PenLineCap.Round;
        path.StrokeLineJoin = PenLineJoin.Round;
        canvas.Children.Add(path);
        return new Viewbox { Width = size, Height = size, Child = canvas };
    }

    private static Button TrayButton(Symbol glyph, string name, Action? action, double size)
    {
        var button = new Button
        {
            Content = glyph == Symbol.Play ? (IconElement)PreviewPlayGlyph() : new SymbolIcon(glyph),
            Width = size, Height = size, Padding = new Thickness(0),
            IsEnabled = action is not null, BorderThickness = new Thickness(0), Background = new SolidColorBrush(Colors.Transparent),
        };
        if (action is not null) button.Click += (_, _) => action();
        AutomationProperties.SetName(button, name);
        ToolTipService.SetToolTip(button, name);
        return button;
    }
}
#endif
