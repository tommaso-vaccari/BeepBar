#if DEBUG
using System.Security;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.Win32;

namespace BeepBar.App;

internal sealed partial class HomePreview
{
    private enum HomeLayoutMode { Column, Strip, Rows, Grid }

    private const string PreviewLayoutRegistryKey = @"Software\BeepBar\Preview";
    private const string PreviewLayoutPreference = "HomeLayout";
    private HomeLayoutMode homeLayout;
    private bool persistHomeLayout;
    private bool useExportedArtworkFallback;
    private DropDownButton? homeLayoutPicker;
    private Grid? homeLayoutTiles;

    private static HomeLayoutMode SavedHomeLayout()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(PreviewLayoutRegistryKey);
            return key?.GetValue(PreviewLayoutPreference) is string value
                && Enum.TryParse<HomeLayoutMode>(value, ignoreCase: true, out var saved) && Enum.IsDefined(saved)
                ? saved : HomeLayoutMode.Column;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or SecurityException)
        {
            return HomeLayoutMode.Column;
        }
    }

    private void SelectHomeLayout(HomeLayoutMode mode)
    {
        if (homeLayout == mode) return;
        homeLayout = mode;
        if (persistHomeLayout)
        {
            try
            {
                using var key = Registry.CurrentUser.CreateSubKey(PreviewLayoutRegistryKey);
                key.SetValue(PreviewLayoutPreference, mode.ToString());
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or SecurityException)
            {
                // The selected layout is still available for the current preview session.
            }
        }
        Render();
    }

    private DropDownButton BuildHomeLayoutPicker(string title)
    {
        var picker = new DropDownButton { Content = title, Margin = new Thickness(0, 0, 10, 0) };
        AutomationProperties.SetAutomationId(picker, "home.layout");
        AutomationProperties.SetName(picker, S("course_layout_f86746"));
        var menu = new MenuFlyout();
        menu.Opening += (_, _) =>
        {
            menu.Items.Clear();
            menu.Items.Add(new MenuFlyoutItem { Text = S("course_layout_f86746"), IsEnabled = false });
            foreach (HomeLayoutMode mode in Enum.GetValues<HomeLayoutMode>())
            {
                bool italian = culture.TwoLetterISOLanguageName == "it";
                string text = mode switch
                {
                    HomeLayoutMode.Strip => italian ? "Striscia" : "Strip",
                    HomeLayoutMode.Rows => italian ? "Righe" : "Rows",
                    HomeLayoutMode.Grid => S("grid_a1b9db"),
                    _ => italian ? "Colonna" : "Column",
                };
                var item = new RadioMenuFlyoutItem { Text = text, GroupName = "HomeLayout", IsChecked = homeLayout == mode };
                AutomationProperties.SetAutomationId(item, $"home.layout.{mode}");
                item.Click += (_, _) => SelectHomeLayout(mode);
                menu.Items.Add(item);
            }
        };
        picker.Flyout = menu;
        return picker;
    }

    private void RenderHomeCards(Course[] visible)
    {
        homeLayoutTiles = null;
        courseCards.Children.Clear();
        courseCards.Spacing = homeLayout == HomeLayoutMode.Rows ? 6 : 8;
        double inset = homeLayout switch { HomeLayoutMode.Grid => -8, HomeLayoutMode.Rows or HomeLayoutMode.Strip => -4, _ => 0 };
        courseCards.Margin = new Thickness(inset, 0, inset, homeLayout == HomeLayoutMode.Strip ? -6 : 0);
        switch (homeLayout)
        {
            case HomeLayoutMode.Strip:
            case HomeLayoutMode.Grid:
                if (visible.Length == 0) break;
                var tiles = new Grid { ColumnSpacing = homeLayout == HomeLayoutMode.Strip ? 10 : 8, RowSpacing = 8 };
                AutomationProperties.SetAutomationId(tiles, "home.layout.cards");
                foreach (var (course, i) in visible.Select((course, i) => (course, i)))
                    tiles.Children.Add(BuildHomeLayoutCard(course, i, homeLayout));
                homeLayoutTiles = tiles;
                tiles.SizeChanged += (_, e) =>
                {
                    if (Math.Abs(e.NewSize.Width - e.PreviousSize.Width) > .5) UpdateHomeLayoutTiles();
                };
                courseCards.Children.Add(tiles);
                UpdateHomeLayoutTiles();
                break;
            case HomeLayoutMode.Rows:
                var hero = visible.Where(course => course.NextTitle is not null)
                    .OrderByDescending(course => course.NextProgress is > 0 and < 100)
                    .ThenByDescending(course => HomeNextLesson(course).Date)
                    .ThenByDescending(course => course.NextNumber)
                    .FirstOrDefault();
                if (hero is not null) courseCards.Children.Add(HomeResumeHero(hero));
                foreach (var (course, i) in visible.Select((course, i) => (course, i)))
                    courseCards.Children.Add(BuildHomeLayoutCard(course, i, homeLayout));
                break;
            default:
                foreach (var (course, i) in visible.Select((course, i) => (course, i)))
                    courseCards.Children.Add(CourseCard(course, i));
                break;
        }
        ShowEmpty(courseCards, "no_results_769bd0");
    }

    private void UpdateHomeLayoutTiles()
    {
        if (homeLayoutTiles is not { } tiles) return;
        bool isStrip = homeLayout == HomeLayoutMode.Strip;
        double width = tiles.ActualWidth > 0 ? tiles.ActualWidth : coursePanel.ActualWidth - 28;
        int count = tiles.Children.Count;
        int columns = isStrip ? Math.Min(count, Math.Clamp((int)(width / 216), 1, 5))
            : width >= 294 && count > 1 ? 2 : 1;
        int rows = (count + columns - 1) / columns;
        double available = pageScroll?.ActualHeight ?? 0;
        double gridHeight = Math.Clamp((available - 180 - (rows - 1) * 8) / rows, 214, 340);
        tiles.ColumnDefinitions.Clear();
        tiles.RowDefinitions.Clear();
        for (int col = 0; col < columns; col++) tiles.ColumnDefinitions.Add(new ColumnDefinition());
        for (int row = 0; row < rows; row++)
            tiles.RowDefinitions.Add(new RowDefinition { Height = isStrip ? GridLength.Auto : new GridLength(gridHeight) });
        for (int i = 0; i < count; i++)
        {
            var tile = (FrameworkElement)tiles.Children[i];
            Grid.SetColumn(tile, i % columns);
            Grid.SetRow(tile, i / columns);
            Grid.SetColumnSpan(tile, !isStrip && columns == 2 && count % 2 == 1 && i == count - 1 ? 2 : 1);
        }
    }

    private FrameworkElement BuildHomeCourseArtwork(Course course)
    {
        var cover = new Border { Background = HomeArtworkBrush(course), CornerRadius = Radius };
        // The published boards show the CSS backing color. The interactive preview also loads the artwork linked by win.css.
        if (useExportedArtworkFallback) return cover;
        string? asset = course.ShortName switch
        {
            "NAML" => "Naml",
            "AMSC" => "Amsc",
            "PC" => "Pc",
            "NMPDE" => "Nmpde",
            "QP" => "Qp",
            _ => null,
        };
        if (asset is not null)
            cover.Child = new Border
            {
                Background = new ImageBrush
                {
                    ImageSource = new BitmapImage(new Uri($"ms-appx:///Assets/HomeCourses/{asset}.png")),
                    Stretch = Stretch.UniformToFill,
                    AlignmentX = asset == "Naml" ? AlignmentX.Right : asset == "Amsc" ? AlignmentX.Left : AlignmentX.Center,
                },
                CornerRadius = Radius, IsHitTestVisible = false,
            };
        return cover;
    }

    private Brush HomeArtworkBrush(Course course) => (Brush)SlidePalette[CourseColor(course)];

    private void SizeHomeLayoutPanels(bool stack, bool strip)
    {
        double viewport = pageScroll?.ActualHeight ?? 0;
        double available = Math.Max(0, viewport - pageHeader.ActualHeight - 42);
        bool fill = currentView == View.Home && homeLayout != HomeLayoutMode.Column && body.ActualWidth >= 700 && !stack;
        coursePanel.MinHeight = fill && !strip ? available : 0;
        double detailHeight = Math.Max(0, available - 12);
        if (fill && strip)
        {
            double height = Math.Max(0, detailHeight - coursePanel.ActualHeight);
            lessonPanel.MinHeight = filePanel.MinHeight = height;
        }
        else
        {
            lessonPanel.MinHeight = fill ? detailHeight * (1.2 / 2.2) : 0;
            filePanel.MinHeight = fill ? detailHeight / 2.2 : 0;
        }
    }

    private CourseLesson HomeNextLesson(Course course) =>
        ReadCourseLessons(course).FirstOrDefault(candidate => candidate.Number == course.NextNumber)
        ?? new CourseLesson(course.NextNumber, course.NextTitle ?? course.Name, fixture.Date ?? new DateOnly(2026, 12, 2),
            course.NextMinutes, course.NextProgress);

    private void OpenHomeNextLesson(Course course)
    {
        if (course.NextTitle is not null) OpenLecture(course, HomeNextLesson(course), play: true);
    }

    private FrameworkElement HomeResumeHero(Course course)
    {
        var lesson = HomeNextLesson(course);
        var cover = new Grid { Height = 168 };
        cover.Children.Add(BuildHomeCourseArtwork(course));
        if (HomeArtworkBrush(course) is SolidColorBrush paint)
        {
            var shade = paint.Color;
            shade.R = (byte)(shade.R * .64);
            shade.G = (byte)(shade.G * .64);
            shade.B = (byte)(shade.B * .64);
            var transparent = shade;
            transparent.A = 0;
            var gradient = new LinearGradientBrush { StartPoint = new(0, 0), EndPoint = new(0, 1) };
            gradient.GradientStops.Add(new GradientStop { Color = shade, Offset = 0 });
            gradient.GradientStops.Add(new GradientStop { Color = transparent, Offset = .45 });
            cover.Children.Add(new Border { Background = gradient, CornerRadius = Radius, IsHitTestVisible = false });
        }

        string verb = lesson.Progress > 0 ? S("resume_2f25ef") : S("start_3abbe1");
        var tag = Badge($"{verb}   L{lesson.Number} · {course.ShortName}", "BbLayerSolidBrush", "BbLabelBrush");
        tag.HorizontalAlignment = HorizontalAlignment.Left;
        tag.VerticalAlignment = VerticalAlignment.Top;
        tag.Margin = new Thickness(12, 11, 0, 0);
        cover.Children.Add(tag);
        const double playSize = 46;
        var play = new Border
        {
            Width = playSize, Height = playSize, CornerRadius = new CornerRadius(playSize / 2),
            Background = HomeArtworkBrush(course), HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(0, 0, 12, 12),
            Child = new SymbolIcon(Symbol.Play) { Foreground = Brush("BbOnAccentBrush") },
        };
        cover.Children.Add(play);

        var text = Text(lesson.Title, "BbBodyStrongLargeTextStyle");
        text.TextWrapping = TextWrapping.Wrap;
        text.MaxLines = 2;
        var labels = new StackPanel { Spacing = 7, Padding = new Thickness(8, 11, 8, 8) };
        labels.Children.Add(text);
        int left = (int)Math.Round(lesson.Minutes * (1 - lesson.Progress / 100d));
        var remaining = Text(lesson.Progress > 0 ? $"{lesson.Progress}% · {Format("left_8e5ef6", Duration(left))}"
            : Duration(lesson.Minutes), "BbCaptionTextStyle", secondary: true);
        var track = new Grid { Height = 4, Background = Brush("BbFill2Brush"), CornerRadius = Radius };
        track.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(lesson.Progress, GridUnitType.Star) });
        track.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(100 - lesson.Progress, GridUnitType.Star) });
        track.Children.Add(new Border { Background = Brush(CourseColor(course)), CornerRadius = Radius });
        labels.Children.Add(TrayRow(null, track, remaining, 18));
        var content = new StackPanel();
        content.Children.Add(cover);
        content.Children.Add(labels);
        var button = new Button
        {
            Content = content, Padding = new Thickness(6), Background = Brush("BbFillBrush"), BorderBrush = Brush("BbHairlineBrush"),
            CornerRadius = Radius, HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Margin = new Thickness(0, 0, 0, 6),
        };
        AutomationProperties.SetAutomationId(button, "home.layout.resume");
        AutomationProperties.SetName(button, $"{verb} {lesson.Title}");
        button.Click += (_, _) => OpenHomeNextLesson(course);
        return button;
    }
}
#endif
