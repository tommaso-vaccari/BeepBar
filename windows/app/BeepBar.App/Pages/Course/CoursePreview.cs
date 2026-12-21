#if DEBUG
using Microsoft.UI;
using Windows.Foundation;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

internal sealed partial class HomePreview
{
    private enum MaterialsFilter { All, New, Yours }

    private sealed record CourseLesson(int Number, string Title, DateOnly Date, int Minutes, int Progress);
    private sealed record CourseMaterial(string Folder, string Name, string Size, DateOnly Date, string State = "", string? Time = null);

    // WinCourse.dc.html uses this schedule and the same lesson titles in the light and dark boards.
    private static readonly string[] NamlTitles =
    [
        "Introduction and linear algebra review", "Matrix factorizations", "Singular value decomposition",
        "Low-rank approximation", "Principal component analysis", "Randomized SVD", "Linear systems and conditioning",
        "Regularization and ridge regression", "Kernel methods", "Support vector machines", "Optimization basics",
        "Convexity", "Least squares and normal equations", "Line search", "Gradient descent and momentum",
        "Adam and adaptive methods", "Stochastic gradient descent", "Neural networks", "Backpropagation",
        "Automatic differentiation", "Physics-informed neural networks", "Convolutional networks",
        "Training in practice", "Graph neural networks",
    ];

    private static readonly CourseMaterial[] NamlMaterials =
    [
        new("Slide", "Lecture 05 - Principal component analysis.pdf", "1,8 MB", new(2026, 10, 6)),
        new("Slide", "Lecture 15 - Gradient descent.pdf", "3,1 MB", new(2026, 10, 29), "mine"),
        new("Slide", "Lecture 16 - Adam.pdf", "2,2 MB", new(2026, 11, 3)),
        new("Slide", "Lecture 22 - Convolutional networks.pdf", "4,0 MB", new(2026, 11, 24)),
        new("Slide", "Lecture 23 - Training in practice.pdf", "2,7 MB", new(2026, 11, 26)),
        new("Slide", "Lecture 24 - Graph neural networks.pdf", "3,3 MB", new(2026, 12, 2), "new", "9:58"),
        new("Esercitazioni", "Lab 06 - Gradient descent.ipynb", "420 KB", new(2026, 10, 30)),
        new("Esercitazioni", "Lab 07 - Autodiff.ipynb", "380 KB", new(2026, 12, 1), "new", "18:20"),
        new("Problem set", "Problem set 8.pdf", "310 KB", new(2026, 11, 24)),
        new("Problem set", "Problem set 9.pdf", "290 KB", new(2026, 12, 2), "new", "10:41"),
        new("Esami", "Exam 2025-06-16.pdf", "1,1 MB", new(2026, 12, 1), "new", "17:05"),
        new("Esami", "Exam rules 2025.pdf", "95 KB", new(2026, 9, 22)),
        new("I tuoi file", "Appunti L15.md", "12 KB", new(2026, 10, 29), "mine"),
        new("I tuoi file", "Homework 3.ipynb", "64 KB", new(2026, 12, 2), "conflict", "10:40"),
    ];

    private readonly Dictionary<(long Course, int Lesson), bool> courseLessonChanges = [];
    private readonly HashSet<int> selectedCourseLessons = [];
    private readonly HashSet<(long Course, string Folder)> toggledCourseFolders = [];
    private readonly StackPanel coursePage = new() { Spacing = 16 };
    private long? displayedCourse;
    private bool showAllCourseLessons;
    private MaterialsFilter materialsFilter;

    private void RenderCourse(Course course)
    {
        secondaryPage.Content = coursePage;
        if (displayedCourse != course.CourseId)
        {
            displayedCourse = course.CourseId;
            selectedCourseLessons.Clear();
            if (parityCourseSelection && course.CourseId == 101) selectedCourseLessons.UnionWith(new[] { 16, 17, 18 });
            showAllCourseLessons = false;
            materialsFilter = MaterialsFilter.All;
            editingMaterial = null;
            materialScrollOffset = 0;
            scrollToExcluded = false;
        }
        else if (materialsScroll is { IsLoaded: true }) materialScrollOffset = materialsScroll.VerticalOffset;
        InitializeMaterialBoard(course);
        materialFeedback.Content = null;
        materialFeedback.Visibility = Visibility.Collapsed;

        CourseLesson[] lessons = ReadCourseLessons(course);
        CourseMaterial[] materials = CourseMaterialFixtures(course);
        int watched = lessons.Count(lesson => CourseLessonDone(course, lesson));
        coursePage.Children.Clear();
        coursePage.Children.Add(BuildCourseCover(course, lessons, watched));
        var panes = new Grid { ColumnSpacing = 12, RowSpacing = 12 };
        panes.ColumnDefinitions.Add(new ColumnDefinition());
        panes.ColumnDefinitions.Add(new ColumnDefinition());
        panes.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        panes.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        AutomationProperties.SetAutomationId(panes, "course.split");
        var recordings = BuildCourseLessonsPane(course, lessons, watched);
        var files = BuildCourseMaterialsPane(course, materials);
        panes.Children.Add(recordings);
        panes.Children.Add(files);
        void Arrange()
        {
            bool stack = panes.ActualWidth is > 0 and < 760;
            panes.ColumnDefinitions[1].Width = new GridLength(stack ? 0 : 1, GridUnitType.Star);
            panes.ColumnSpacing = stack ? 0 : 12;
            Grid.SetColumn(files, stack ? 0 : 1);
            Grid.SetRow(files, stack ? 1 : 0);
            double paneHeight = stack ? 380 : Math.Max(270, (pageScroll?.ActualHeight ?? 768) - 268);
            recordings.Height = paneHeight;
            files.Height = paneHeight;
        }
        Grid.SetColumn(files, 1);
        panes.SizeChanged += (_, _) => Arrange();
        coursePage.SizeChanged += ResizePane;
        panes.Unloaded += (_, _) => coursePage.SizeChanged -= ResizePane;
        coursePage.Children.Add(panes);
        Arrange();
        DrawMaterialFeedback(course);

        void ResizePane(object sender, SizeChangedEventArgs args) => Arrange();
    }

    private Border BuildCourseCover(Course course, CourseLesson[] lessons, int watched)
    {
        var cover = new StackPanel { Spacing = 5, VerticalAlignment = VerticalAlignment.Bottom };
        var title = Text(course.Name, "BbHeroTitleTextStyle");
        title.Foreground = OnMedia;
        title.TextWrapping = TextWrapping.Wrap;
        AutomationProperties.SetAutomationId(title, "course.cover.title");
        cover.Children.Add(title);
        string status = course.Status is null ? string.Empty : $"● {S(CourseStatus(course.Status).Key)} · ";
        var metadata = Text(
            $"{status}{Format("to_watch_h_99a75e", lessons.Length - watched, course.HoursLeft)} · {Format("done_1c066a", Count("lessons_52d306", lessons.Length), watched)} · {PreviewCoursePath(course)}",
            "BbCaptionTextStyle");
        metadata.Foreground = OnMedia;
        metadata.TextWrapping = TextWrapping.Wrap;
        AutomationProperties.SetAutomationId(metadata, "course.cover.meta");
        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Bottom };
        var next = lessons.FirstOrDefault(lesson => lesson.Progress is > 0 and < 100 && !CourseLessonDone(course, lesson))
            ?? lessons.FirstOrDefault(lesson => !CourseLessonDone(course, lesson));
        var resumeLabel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        const double resumeGlyphSize = 24;
        var resumeInk = (Brush)SlidePalette["BbLabelBrush"];
        resumeLabel.Children.Add(new Border
        {
            Width = resumeGlyphSize, Height = resumeGlyphSize, CornerRadius = new CornerRadius(resumeGlyphSize / 2),
            Background = Brush(CourseColor(course)), VerticalAlignment = VerticalAlignment.Center,
            Child = PreviewPlayGlyph(WhitePlaybackGlyph),
        });
        var resumeText = Text(next is null ? S("all_done_4396d8") : Format("resume_lesson_aaf63c", next.Number), "BbBodyStrongTextStyle");
        resumeText.Foreground = resumeInk;
        resumeText.VerticalAlignment = VerticalAlignment.Center;
        resumeLabel.Children.Add(resumeText);
        var resume = new Button { Content = resumeLabel, Background = WhitePlaybackGlyph,
            Foreground = resumeInk, IsEnabled = next is not null };
        AutomationProperties.SetAutomationId(resume, "course.cover.button[0]");
        if (next is not null) resume.Click += (_, _) => OpenLecture(course, next, play: true);
        actions.Children.Add(resume);
        var attended = new Button { Content = $"✓  {S("in_class_ebe6a9")}", IsEnabled = next is not null };
        AutomationProperties.SetAutomationId(attended, "course.cover.button[1]");
        if (next is not null) attended.Click += (_, _) => SetCourseLessonDone(course, next, true);
        actions.Children.Add(attended);

        var detail = ResponsiveHeader(metadata, actions, 680, 12);
        detail.SizeChanged += (_, e) =>
        {
            actions.Orientation = e.NewSize.Width < 235 ? Orientation.Vertical : Orientation.Horizontal;
            title.Style = (Style)Application.Current.Resources[e.NewSize.Width < 520 ? "BbDialogTitleTextStyle" : "BbHeroTitleTextStyle"];
        };
        cover.Children.Add(detail);
        var tint = ((SolidColorBrush)Brush(CourseColor(course))).Color;
        var backdrop = new LinearGradientBrush { StartPoint = new Point(0, 0), EndPoint = new Point(1, 1) };
        backdrop.GradientStops.Add(new GradientStop { Offset = 0, Color = Blend(tint, MediaBackdrop, .26) });
        backdrop.GradientStops.Add(new GradientStop { Offset = .58, Color = tint });
        backdrop.GradientStops.Add(new GradientStop { Offset = 1, Color = Blend(tint, WhitePlaybackGlyph.Color, .12) });
        var container = new Border
        {
            MinHeight = 148, Padding = new Thickness(24, 20, 24, 20), CornerRadius = Radius,
            Background = backdrop, BorderBrush = new SolidColorBrush(Blend(tint, WhitePlaybackGlyph.Color, .20)),
            BorderThickness = new Thickness(1), Child = cover,
        };
        AutomationProperties.SetAutomationId(container, "course.cover");
        return container;
    }

    private Border BuildCourseLessonsPane(Course course, CourseLesson[] lessons, int watched)
    {
        var choices = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        choices.Children.Add(CourseToggle(S("to_do_a08145"), !showAllCourseLessons, () =>
        {
            showAllCourseLessons = false;
            selectedCourseLessons.Clear();
            RenderCourse(course);
        }));
        choices.Children.Add(CourseToggle(S("all_cdafc0"), showAllCourseLessons, () =>
        {
            showAllCourseLessons = true;
            RenderCourse(course);
        }));
        var add = new Button { Content = new SymbolIcon(Symbol.Add) };
        AutomationProperties.SetName(add, S("from_webex_link_2c8b48"));
        add.Click += async (_, _) => await AddWebexLesson();
        choices.Children.Add(add);
        AutomationProperties.SetAutomationId(choices, "course.lessons.filter");
        var heading = CoursePaneHeading("course.lessons.header", S("lessons_fd7e5a"),
            Format("done_1c066a", Count("lessons_52d306", lessons.Length), watched), choices);

        var lessonList = new StackPanel { Padding = new Thickness(9, 0, 9, 12) };
        int groupIndex = 0;
        int rowIndex = 0;
        var filtered = lessons.Where(lesson => (showAllCourseLessons || !CourseLessonDone(course, lesson))
            && Matches(lesson.Title, lesson.Number.ToString(culture)));
        foreach (var group in filtered.GroupBy(lesson => MondayOf(lesson.Date)))
        {
            var groupHeader = TrayRow(null, Text(Format("week_of_7ba7e5", Day(group.Key, "d MMM")), "BbCaptionStrongTextStyle", secondary: true),
                Text(Count("to_do_f2c732", group.Count(lesson => !CourseLessonDone(course, lesson))), "BbCaptionStrongTextStyle", secondary: true), 33);
            groupHeader.Margin = new Thickness(8, groupIndex == 0 ? 2 : 0, 8, 0);
            AutomationProperties.SetAutomationId(groupHeader, $"course.lessons.group[{groupIndex++}]");
            lessonList.Children.Add(groupHeader);
            foreach (CourseLesson lesson in group) lessonList.Children.Add(BuildCourseLessonRow(course, lesson, rowIndex++));
        }
        ShowEmpty(lessonList, filter.Length > 0 ? "no_results_769bd0" : "all_caught_up_9c24b6");

        FrameworkElement? footer = null;
        if (selectedCourseLessons.Count > 0)
        {
            var commands = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
            var done = new Button { Content = IconLabel(Symbol.Accept, S("mark_as_done_a68d26")),
                Background = Brush("BbAccentBrush"), Foreground = Brush("BbOnAccentBrush") };
            done.Click += (_, _) =>
            {
                foreach (int number in selectedCourseLessons)
                {
                    courseLessonChanges[(course.CourseId, number)] = true;
                    string id = $"l{course.CourseId}-{number}";
                    if (watchlist.Any(entry => entry.Id == id)) completedLessons.Add(id);
                }
                UpdateWatchlistBadge();
                selectedCourseLessons.Clear();
                RenderCourse(course);
            };
            commands.Children.Add(done);
            var queue = new Button { Content = new SymbolIcon(Symbol.Bookmarks) };
            AutomationProperties.SetName(queue, S("watchlist_c24fbf"));
            queue.Click += (_, _) =>
            {
                foreach (CourseLesson lesson in lessons.Where(lesson => selectedCourseLessons.Contains(lesson.Number)))
                    QueueCourseLesson(course, lesson);
                selectedCourseLessons.Clear();
                RenderCourse(course);
            };
            commands.Children.Add(queue);
            commands.Children.Add(TrayButton(Symbol.Cancel, S("close_c35e5c"), () => { selectedCourseLessons.Clear(); RenderCourse(course); }, 32));
            var selectionBar = Surface(ResponsiveHeader(Text(Count("lessons_selected_a7838a", selectedCourseLessons.Count), "BbBodyStrongTextStyle"),
                commands, 425, 8), "course.lessons.selectionBar", new Thickness(12, 8, 12, 8));
            var surface = ((SolidColorBrush)Brush("BbLayerSolidBrush")).Color;
            var tint = ((SolidColorBrush)Brush(CourseColor(course))).Color;
            var bar = new LinearGradientBrush { StartPoint = new Point(0, 0), EndPoint = new Point(1, 1) };
            bar.GradientStops.Add(new GradientStop { Offset = 0, Color = Blend(surface, tint, .18) });
            bar.GradientStops.Add(new GradientStop { Offset = 1, Color = Blend(surface, tint, .06) });
            selectionBar.Background = bar;
            selectionBar.BorderBrush = new SolidColorBrush(Blend(surface, tint, .30));
            selectionBar.BorderThickness = new Thickness(1);
            footer = selectionBar;
            footer.Margin = new Thickness(14, 4, 14, 14);
        }
        return CoursePane("course.lessons", heading, lessonList, footer, overlayFooter: true);
    }

    private FrameworkElement BuildCourseLessonRow(Course course, CourseLesson lesson, int index)
    {
        bool selected = selectedCourseLessons.Contains(lesson.Number);
        var check = new CheckBox { IsChecked = CourseLessonDone(course, lesson), Padding = new Thickness(0), MinWidth = 0, Width = 27 };
        AutomationProperties.SetName(check, Format("mark_as_done_aa72a0", lesson.Title));
        check.Click += (_, _) => SetCourseLessonDone(course, lesson, check.IsChecked == true);
        var trailing = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
        if (selected)
        {
            trailing.Children.Add(TrayButton(Symbol.Play, Format("resume_lesson_aaf63c", lesson.Number),
                () => OpenLecture(course, lesson, play: true), 28));
            trailing.Children.Add(TrayButton(Symbol.Bookmarks, S("watchlist_c24fbf"), () => QueueCourseLesson(course, lesson), 28));
        }
        else
        {
            if (lesson.Progress is > 0 and < 100)
                trailing.Children.Add(new ProgressBar
                {
                    Width = 44, Value = lesson.Progress, Maximum = 100, Foreground = Brush(CourseColor(course)),
                    VerticalAlignment = VerticalAlignment.Center,
                });
            int remaining = (int)Math.Round(lesson.Minutes * (100 - lesson.Progress) / 100.0);
            string duration = lesson.Progress is > 0 and < 100 ? Format("left_8e5ef6", $"{remaining} min") : Duration(lesson.Minutes);
            var time = Text(duration, "BbCaptionTextStyle", secondary: true);
            time.VerticalAlignment = VerticalAlignment.Center;
            trailing.Children.Add(time);
        }
        var row = Row(check, $"{lesson.Number} · {lesson.Title}", Day(lesson.Date, "ddd d MMM"), trailing, rowHeight: 48, inset: 4);
        row.Padding = new Thickness(8, 4, 8, 4);
        AutomationProperties.SetAutomationId(row, $"course.lessons.row[{index}]");
        if (selected) row.Background = Brush("BbSelectionBrush");
        row.Tapped += (_, args) =>
        {
            if (args.Handled) return;
            if (!selectedCourseLessons.Add(lesson.Number)) selectedCourseLessons.Remove(lesson.Number);
            RenderCourse(course);
        };
        return row;
    }

    private Border BuildCourseMaterialsPane(Course course, CourseMaterial[] materials)
    {
        var excluded = materials.Where(file => materialEdits.IsExcluded(MaterialId(course.CourseId, file))).ToArray();
        int downloaded = materials.Length - excluded.Length;
        bool showExcluded = showExcludedMaterials.Contains(course.CourseId);
        var tabs = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        foreach (var (option, label) in new[]
        {
            (MaterialsFilter.All, S("all_4a237e")), (MaterialsFilter.New, S("new_8a5281")), (MaterialsFilter.Yours, S("yours_11edd9")),
        })
            tabs.Children.Add(CourseToggle(label, materialsFilter == option, () =>
            {
                materialsFilter = option;
                editingMaterial = null;
                RenderCourse(course);
            }));

        var heading = CoursePaneHeading("course.materials.header", S("materials_c1d7e8"), Count("files_edab2b", downloaded), tabs);
        var list = new StackPanel();
        var labels = CourseFileColumns(Text(S("name_aa7f99"), "BbCaptionStrongTextStyle", secondary: true),
            S("modified_e62fac"), S("size_378b8a"), 32);
        labels.Background = Brush("BbFillBrush");
        list.Children.Add(labels);
        var matching = materials.Where(file => !materialEdits.IsExcluded(MaterialId(course.CourseId, file)) &&
            Matches(materialEdits.Name(MaterialId(course.CourseId, file)), materialEdits.Folder(MaterialId(course.CourseId, file))) && materialsFilter switch
        {
            MaterialsFilter.New => file.State == "new",
            MaterialsFilter.Yours => file.State is "mine" or "conflict",
            _ => true,
        });
        var groups = SortMaterialFolders(course, matching).ToArray();
        var quickLookFiles = groups.SelectMany(group => group).ToArray();
        int index = 0;
        foreach (var folder in groups)
        {
            var folderKey = (course.CourseId, folder.Key);
            bool expanded = MaterialFolderOpensByDefault(folder.Key) != toggledCourseFolders.Contains(folderKey);
            var folderButton = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(0), Background = new SolidColorBrush(Colors.Transparent), BorderThickness = new Thickness(0),
                Content = CourseFileColumns(TrayRow(Text(expanded ? "⌄" : "›", "BbBodyTextStyle", secondary: true),
                    TrayRow(new SymbolIcon(Symbol.Folder) { Foreground = Brush("BbWarnBrush"), Width = 24 },
                        Text(folder.Key, "BbBodyStrongTextStyle"), null, 36), null, 36), Count("files_edab2b", folder.Count()), "", 38),
            };
            folderButton.Click += (_, _) =>
            {
                if (!toggledCourseFolders.Add(folderKey)) toggledCourseFolders.Remove(folderKey);
                RenderCourse(course);
            };
            AutomationProperties.SetName(folderButton, folder.Key);
            AutomationProperties.SetAutomationId(folderButton, $"course.materials.row[{index++}]");
            ConfigureFolderDrop(folderButton, course, folder.Key, materials);
            bool exampleDrop = IsExampleDropTarget(course, folder.Key)
                && materialsFilter == MaterialsFilter.All && filter.Length == 0;
            if (exampleDrop)
            {
                var anchor = new Grid();
                anchor.Children.Add(folderButton);
                var ghost = ExampleDragGhost(course);
                ghost.VerticalAlignment = VerticalAlignment.Top;
                Canvas.SetZIndex(anchor, 1);
                anchor.Children.Add(ghost);
                list.Children.Add(anchor);
            }
            else list.Children.Add(folderButton);
            if (!expanded) continue;
            int position = 0;
            foreach (CourseMaterial file in folder)
            {
                if (exampleDrop && position == 1) list.Children.Add(ExampleDropPosition(course));
                list.Children.Add(BuildMaterialFileRow(course, file, materials, quickLookFiles, index++));
                position++;
            }
        }
        if (index == 0) list.Children.Add(Text(S("no_results_769bd0"), "BbBodyTextStyle", secondary: true));
        if (showExcluded && excluded.Length > 0) list.Children.Add(BuildExcludedMaterials(course, excluded));

        string excludes = excluded.Length == 1 ? S("1_excluded_46086b") : Count("excluded_ef977a", excluded.Length);
        string status = $"{Count("files_edab2b", downloaded)} · {Format("updated_at_bb14b1", fixture.LastSync ?? string.Empty)}";
        var footerText = Text(excluded.Length > 0 ? $"{status} · {excludes}" : status, "BbCaptionTextStyle", secondary: true);
        footerText.TextWrapping = TextWrapping.Wrap;
        FrameworkElement footerContent = footerText;
        if (excluded.Length > 0)
        {
            var toggle = new HyperlinkButton { Content = showExcluded ? S("hide_excluded_64c996") : excludes, Padding = new Thickness(0) };
            AutomationProperties.SetAutomationId(toggle, "course.materials.toggleExcluded");
            toggle.Click += (_, _) =>
            {
                if (!showExcludedMaterials.Add(course.CourseId)) showExcludedMaterials.Remove(course.CourseId);
                else scrollToExcluded = true;
                editingMaterial = null;
                RenderCourse(course);
            };
            footerContent = ResponsiveHeader(footerText, toggle, 345, 8);
        }
        var footer = new Border
        {
            MinHeight = 35, Padding = new Thickness(15, 5, 15, 5), Background = Brush("BbFillBrush"), Child = footerContent,
        };
        AutomationProperties.SetAutomationId(footer, "course.materials.footer");
        return CoursePane("course.materials", heading, list, footer);
    }

    private Grid CourseFileColumns(FrameworkElement content, string date, string size, double height)
    {
        var columns = new Grid { MinHeight = height, Padding = new Thickness(14, 0, 14, 0), ColumnSpacing = 8, Background = new SolidColorBrush(Colors.Transparent) };
        columns.ColumnDefinitions.Add(new ColumnDefinition());
        columns.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(65) });
        columns.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(62) });
        var modified = Text(date, "BbCaptionTextStyle", secondary: true);
        var amount = Text(size, "BbCaptionTextStyle", secondary: true);
        modified.HorizontalAlignment = amount.HorizontalAlignment = HorizontalAlignment.Right;
        modified.VerticalAlignment = amount.VerticalAlignment = content.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(modified, 1);
        Grid.SetColumn(amount, 2);
        columns.Children.Add(content);
        columns.Children.Add(modified);
        columns.Children.Add(amount);
        columns.SizeChanged += (_, e) =>
        {
            bool compact = e.NewSize.Width < 360;
            columns.ColumnDefinitions[1].Width = new GridLength(compact ? 0 : 65);
            columns.ColumnDefinitions[2].Width = new GridLength(compact ? 0 : 62);
            modified.Visibility = amount.Visibility = compact ? Visibility.Collapsed : Visibility.Visible;
        };
        return columns;
    }

    private Grid CoursePaneHeading(string id, string title, string summary, FrameworkElement actions)
    {
        var labels = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        labels.Children.Add(Text(title, "BbSubtitleTextStyle"));
        labels.Children.Add(Text(summary, "BbCaptionTextStyle", secondary: true));
        var header = ResponsiveHeader(labels, actions, 420, 10);
        header.MinHeight = 54;
        header.Padding = new Thickness(19, 8, 15, 5);
        AutomationProperties.SetAutomationId(header, id);
        return header;
    }

    private Border CoursePane(string id, FrameworkElement header, FrameworkElement content, FrameworkElement? footer, bool overlayFooter = false)
    {
        var pane = new Grid();
        pane.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        pane.RowDefinitions.Add(new RowDefinition());
        pane.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        pane.Children.Add(header);
        var scroll = new ScrollViewer { Content = content, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        if (id == "course.materials")
        {
            materialsScroll = scroll;
            double offset = materialScrollOffset;
            bool toEnd = scrollToExcluded;
            scrollToExcluded = false;
            scroll.Loaded += (_, _) =>
            {
                if (toEnd || offset > 0) scroll.ChangeView(null, toEnd ? scroll.ScrollableHeight : offset, null, disableAnimation: true);
            };
        }
        Grid.SetRow(scroll, 1);
        pane.Children.Add(scroll);
        if (footer is not null)
        {
            Grid.SetRow(footer, overlayFooter ? 1 : 2);
            footer.VerticalAlignment = VerticalAlignment.Bottom;
            pane.Children.Add(footer);
        }
        return Surface(pane, id, new Thickness(0));
    }

    private Button CourseToggle(string label, bool active, Action change)
    {
        var title = Text(label, active ? "BbBodyStrongTextStyle" : "BbBodyTextStyle");
        var button = new Button
        {
            Content = title, Padding = new Thickness(10, 4, 10, 4), MinHeight = 30, BorderThickness = new Thickness(0),
            Background = active ? Brush("BbSurface2Brush") : Brush("BbFillBrush"),
        };
        AutomationProperties.SetName(button, label);
        button.Click += (_, _) => change();
        return button;
    }

    private static CourseLesson[] NamlLessons()
    {
        var lessons = new CourseLesson[NamlTitles.Length];
        DateOnly day = new(2026, 12, 1);
        for (int i = lessons.Length - 1; i >= 0; i--)
        {
            while (day.DayOfWeek is not (DayOfWeek.Tuesday or DayOfWeek.Thursday)) day = day.AddDays(-1);
            int number = i + 1;
            lessons[i] = new CourseLesson(number, NamlTitles[i], day, 90 + ((number * 37) % 9), number <= 14 ? 100 : number == 15 ? 62 : 0);
            day = day.AddDays(-1);
        }
        return lessons;
    }

    private CourseLesson[] ReadCourseLessons(Course course) => course.CourseId == 101
        ? NamlLessons()
        : fixture.LessonRows.Where(lesson => lesson.CourseId == course.CourseId)
            .Select(lesson => new CourseLesson(lesson.Number, lesson.Title, lesson.Day ?? fixture.Date ?? new DateOnly(2026, 12, 2),
                lesson.Minutes, lesson.IsDone ? 100 : lesson.Number == course.NextNumber ? course.NextProgress : 0)).ToArray();

    private CourseMaterial[] ReadCourseMaterials(Course course) => course.CourseId == 101
        ? NamlMaterials
        : fixture.FileRows.Where(row => row.CourseId == course.CourseId)
            .Select(row => new CourseMaterial(row.File.Folder, row.File.Name, "", fixture.Date ?? new DateOnly(2026, 12, 2),
                row.File.State, row.File.Time)).ToArray();

    private bool CourseLessonDone(Course course, CourseLesson lesson)
    {
        if (courseLessonChanges.TryGetValue((course.CourseId, lesson.Number), out bool done)) return done;
        return lesson.Progress == 100 || completedLessons.Contains($"l{course.CourseId}-{lesson.Number}");
    }

    private void SetCourseLessonDone(Course course, CourseLesson lesson, bool done)
    {
        courseLessonChanges[(course.CourseId, lesson.Number)] = done;
        selectedCourseLessons.Remove(lesson.Number);
        string id = $"l{course.CourseId}-{lesson.Number}";
        if (watchlist.Any(entry => entry.Id == id)) SetWatchlistDone(id, done);
        else Render();
    }

    private void QueueCourseLesson(Course course, CourseLesson lesson)
    {
        string id = $"l{course.CourseId}-{lesson.Number}";
        if (!watchlist.Any(entry => entry.Id == id))
        {
            int? progress = lesson.Progress is > 0 and < 100 ? lesson.Progress : null;
            watchlist.Add(new WatchlistEntry(id, course.CourseId, lesson.Number, lesson.Title, lesson.Date, lesson.Minutes,
                progress is null ? WatchlistGroup.Queue : WatchlistGroup.Resume, progress));
            UpdateWatchlistBadge();
        }
    }

    private static DateOnly MondayOf(DateOnly date) => date.AddDays(-(((int)date.DayOfWeek + 6) % 7));

}
#endif
