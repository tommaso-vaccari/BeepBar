#if DEBUG
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

internal sealed partial class HomePreview
{
    private enum TrayPanelBoard { List, Expanded, Grid, GridOpen }
    private enum TrayProgressMode { Histogram, Pie, Hidden }
    private readonly Dictionary<long, CourseLesson> trayAttendanceUndo = [];
    private TrayProgressMode trayProgressMode;

    private void RenderTrayCourses(StackPanel rows, Action<Action?> open, Action refresh, Action refreshHero, bool compact)
    {
        rows.Children.Clear();
        rows.Spacing = trayGrid ? 8 : 2;
        int perRow = trayGrid && !compact ? 2 : 1;
        for (int first = 0; first < fixture.Cards.Length; first += perRow)
        {
            int expandedIndex = -1;
            var pair = new Grid { ColumnSpacing = 8 };
            for (int slot = 0; slot < perRow; slot++)
                pair.ColumnDefinitions.Add(new ColumnDefinition());
            for (int i = first; i < Math.Min(first + perRow, fixture.Cards.Length); i++)
            {
                var course = fixture.Cards[i];
                bool expanded = expandedTrayCourse == course.CourseId;
                var heading = BuildTrayCourseHeading(course, i, expanded, refresh);
                Grid.SetColumn(heading, i - first);
                pair.Children.Add(heading);
                if (expanded) expandedIndex = i;
            }

            if (expandedIndex < 0)
            {
                rows.Children.Add(pair);
                continue;
            }

            var expandedCourse = fixture.Cards[expandedIndex];
            var detail = BuildTrayCourseDetail(expandedCourse, expandedIndex, open, refresh, refreshHero);
            var contents = new StackPanel { Spacing = 0 };
            if (trayGrid) rows.Children.Add(pair);
            else contents.Children.Add(pair);
            contents.Children.Add(detail);
            var region = new Border
            {
                Child = contents, Background = TrayCourseTint(expandedCourse), CornerRadius = Radius,
                BorderBrush = Brush("BbHairlineBrush"), BorderThickness = new Thickness(1),
            };
            AutomationProperties.SetAutomationId(region, $"tray.course.expanded[{expandedIndex}]");
            rows.Children.Add(region);
        }
    }

    private Button BuildTrayCourseHeading(Course course, int index, bool expanded, Action refresh)
    {
        string courseName = course.CourseId == 103 ? course.Name : course.ShortName;
        var title = Text(courseName, "BbBodyStrongTextStyle");
        title.TextTrimming = TextTrimming.CharacterEllipsis;
        var status = course.Status is null ? default : CourseStatus(course.Status);
        var remaining = Text(Count("to_watch_bb659b", Math.Max(0, course.ToWatch - (trayAttendanceUndo.ContainsKey(course.CourseId) ? 1 : 0))),
            "BbCaptionTextStyle", secondary: true);
        remaining.TextTrimming = TextTrimming.CharacterEllipsis;
        FrameworkElement content;
        if (trayGrid)
        {
            var art = new Grid();
            art.Children.Add(TrayCourseArt(course, 28));
            int updates = course.Mark + course.NewFiles;
            if (updates > 0)
            {
                const double size = 20;
                var count = Text(updates.ToString(culture), "BbCaptionStrongTextStyle", color: "BbOnAccentBrush");
                count.HorizontalAlignment = HorizontalAlignment.Center;
                count.VerticalAlignment = VerticalAlignment.Center;
                art.Children.Add(new Border
                {
                    Width = size, Height = size, CornerRadius = new CornerRadius(size / 2),
                    HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top,
                    Margin = new Thickness(0, -6, -6, 0), Background = Brush("BbNewBrush"), Child = count,
                });
            }
            var tile = new StackPanel { Spacing = 5 };
            var name = TrayRow(art, title, null, 28);
            name.ColumnSpacing = 8;
            tile.Children.Add(name);
            var statusLine = TrayRow(status.Ink is null ? null : Text("●", "BbCaptionTextStyle", color: status.Ink),
                remaining, null, 14);
            statusLine.ColumnSpacing = 4;
            tile.Children.Add(statusLine);
            if (BuildTrayProgress(course, isTile: true) is { } progress) tile.Children.Add(progress);
            content = tile;
        }
        else
        {
            var courseNames = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            courseNames.Children.Add(title);
            if (course.Mark > 0)
                courseNames.Children.Add(Badge($"● {Count("new_03adbb", course.Mark)}", "BbNewBackgroundBrush", "BbNewInkBrush"));
            var metadata = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            metadata.Children.Add(remaining);
            var word = Text(status.Key is null ? string.Empty : $"● {S(status.Key)}", "BbCaptionTextStyle", color: status.Ink);
            metadata.Children.Add(word);
            var names = new StackPanel { Children = { courseNames, metadata } };
            var trailing = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12 };
            var progress = BuildTrayProgress(course, isTile: false);
            if (progress is not null) trailing.Children.Add(progress);
            trailing.Children.Add(Text(expanded ? "⌄" : "›", "BbHeadingTextStyle", secondary: true));
            var row = TrayRow(TrayCourseArt(course, 38), names, trailing, 56);
            row.SizeChanged += (_, e) =>
            {
                if (progress is not null) progress.Visibility = e.NewSize.Width >= 300 ? Visibility.Visible : Visibility.Collapsed;
                word.Visibility = e.NewSize.Width >= 270 ? Visibility.Visible : Visibility.Collapsed;
            };
            content = row;
        }
        var button = new Button
        {
            Content = content, MinHeight = trayGrid ? 92 : 56,
            Padding = trayGrid ? new Thickness(10) : new Thickness(8, 0, 12, 0),
            CornerRadius = Radius, HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Background = trayGrid ? TrayCourseTint(course) : new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(trayGrid ? 1 : 0),
            BorderBrush = Brush(expanded ? CourseColor(course) : "BbHairlineBrush"),
        };
        AutomationProperties.SetName(button, course.Name);
        AutomationProperties.SetAutomationId(button, $"tray.course[{index}]");
        bool italian = culture.TwoLetterISOLanguageName == "it";
        AutomationProperties.SetHelpText(button, expanded
            ? italian ? "Chiudi le azioni del corso" : "Hide course actions"
            : italian ? "Mostra le azioni del corso" : "Show course actions");
        button.Click += (_, _) =>
        {
            expandedTrayCourse = expanded ? null : course.CourseId;
            refresh();
        };
        return button;
    }

    private FrameworkElement? BuildTrayProgress(Course course, bool isTile)
    {
        if (trayProgressMode == TrayProgressMode.Hidden || course.Histogram.Length == 0) return null;
        if (trayProgressMode == TrayProgressMode.Histogram)
        {
            var bars = BuildHistogram(course, isTile ? 14 : 18);
            if (!isTile) bars.Width = 64;
            bars.ColumnSpacing = 1;
            return bars;
        }

        int done = TrayCompletedCount(course);
        var label = Text($"{done}/{course.Histogram.Length}", "BbCaptionTextStyle", secondary: true);
        var pie = new ProgressRing
        {
            IsIndeterminate = false, Value = done * 100d / course.Histogram.Length,
            Width = 16, Height = 16, Foreground = Brush(CourseColor(course)), IsTabStop = false,
        };
        return new StackPanel
        {
            Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center,
            Children = { pie, label },
        };
    }

    private int TrayCompletedCount(Course course) =>
        Math.Min(course.Histogram.Length, course.Histogram.Count(segment => segment.Watched >= 1)
            + (trayAttendanceUndo.ContainsKey(course.CourseId) ? 1 : 0));

    private Brush TrayCourseTint(Course course)
    {
        var baseColor = ((SolidColorBrush)Brush("BbLayerSolidBrush")).Color;
        var accent = ((SolidColorBrush)Brush(CourseColor(course))).Color;
        var gradient = new LinearGradientBrush { StartPoint = new(0, 0), EndPoint = new(1, 1) };
        gradient.GradientStops.Add(new GradientStop { Offset = 0, Color = Blend(baseColor, accent, .15) });
        gradient.GradientStops.Add(new GradientStop { Offset = 1, Color = Blend(baseColor, accent, .06) });
        return gradient;
    }

    private FrameworkElement BuildTrayCourseDetail(Course course, int index, Action<Action?> open, Action refresh, Action refreshHero)
    {
        var detail = new StackPanel
        {
            Spacing = 8, MinHeight = trayGrid ? 117 : 105,
            Padding = new Thickness(trayGrid ? 10 : 8, trayGrid ? 12 : 2, trayGrid ? 10 : 8, 10),
        };
        AutomationProperties.SetAutomationId(detail, $"tray.course.detail[{index}]");
        string summary = course.Histogram.Length == 0 ? course.Name
            : Format("of_lessons_done_722a58", TrayCompletedCount(course), course.Histogram.Length);
        if (course.HoursLeft > 0) summary += Format("left_to_watch_d230f3", $"~{course.HoursLeft} h");
        var status = Text(summary, "BbCaptionTextStyle", secondary: true);
        status.TextWrapping = TextWrapping.Wrap;
        detail.Children.Add(status);

        var first = HomeNextLesson(course);
        var incomplete = ReadCourseLessons(course).Where(lesson => !CourseLessonDone(course, lesson)).ToArray();
        var playback = course.NextTitle is null ? null : !CourseLessonDone(course, first) ? first : incomplete.FirstOrDefault();
        var latest = incomplete.OrderByDescending(lesson => lesson.Date).ThenByDescending(lesson => lesson.Number).FirstOrDefault() ?? playback;
        bool canUndo = trayAttendanceUndo.TryGetValue(course.CourseId, out var marked);
        if (playback is not null || canUndo)
        {
            var actions = new Grid { ColumnSpacing = 6 };
            actions.ColumnDefinitions.Add(new ColumnDefinition());
            actions.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            detail.Children.Add(actions);
            if (playback is { } lesson)
            {
                var caption = Text($"L{lesson.Number} · {lesson.Title}", "BbCaptionStrongTextStyle");
                caption.TextTrimming = TextTrimming.CharacterEllipsis;
                var amount = Text(lesson.Progress > 0 ? $"{lesson.Progress}%" : Duration(lesson.Minutes), "BbCaptionTextStyle", secondary: true);
                var leading = new Border { Width = 20, Child = PreviewPlayGlyph(Brush(CourseColor(course))) };
                var label = TrayRow(leading,
                    caption, amount, 30);
                label.ColumnSpacing = 6;
                label.SizeChanged += (_, e) => amount.Visibility = e.NewSize.Width < 176 ? Visibility.Collapsed : Visibility.Visible;
                actions.Children.Add(ActionButton(label, Format("resume_e7115f", lesson.Title), "play", 32, "BbSurface2Brush",
                    () => open(() => OpenLecture(course, lesson, play: true))));
            }
            if (canUndo || latest is not null)
            {
                string text = canUndo ? S("undo_524dfc") : $"✓ {S("in_class_ebe6a9")}";
                var attendance = ActionButton(Text(text, "BbCaptionStrongTextStyle", color: "BbOkInkBrush"), text, "attendance", 32,
                    "BbOkBackgroundBrush", () =>
                    {
                        if (canUndo)
                        {
                            trayAttendanceUndo.Remove(course.CourseId);
                            SetCourseLessonDone(course, marked!, false);
                        }
                        else if (latest is not null)
                        {
                            trayAttendanceUndo[course.CourseId] = latest;
                            SetCourseLessonDone(course, latest, true);
                        }
                        refreshHero();
                        refresh();
                    });
                Grid.SetColumn(attendance, 1);
                actions.Children.Add(attendance);
            }
        }

        var links = new Grid { ColumnSpacing = 6 };
        links.ColumnDefinitions.Add(new ColumnDefinition());
        links.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(course.NewFiles > 0 ? 1 : 0, GridUnitType.Star) });
        if (course.NewFiles > 0)
        {
            string label = course.NewFiles == 1 ? $"1 {S("new_file_a4d5ab")}" : Format("new_files_4344f0", course.NewFiles);
            links.Children.Add(ActionButton(Text(label, "BbCaptionStrongTextStyle", color: "BbNewInkBrush"), label, "newFiles", 28,
                "BbNewBackgroundBrush", () => open(() =>
                {
                    SelectCourse(course.CourseId);
                    materialsFilter = MaterialsFilter.New;
                    RenderCourse(course);
                })));
        }
        string openLabel = culture.TwoLetterISOLanguageName == "it" ? "Apri corso" : "Open course";
        var showCourse = ActionButton(Text($"{openLabel} ›", "BbCaptionStrongTextStyle"), openLabel, "open", 28,
            "BbSurface2Brush", () => open(() => SelectCourse(course.CourseId)));
        if (course.NewFiles > 0) Grid.SetColumn(showCourse, 1);
        links.Children.Add(showCourse);
        detail.Children.Add(links);
        return detail;

        Button ActionButton(FrameworkElement content, string label, string id, double height, string brush, Action action)
        {
            var button = new Button
            {
                Content = content, MinHeight = height, Padding = new Thickness(6, 0, 6, 0),
                Background = Brush(brush), BorderThickness = new Thickness(0), CornerRadius = Radius,
                HorizontalAlignment = HorizontalAlignment.Stretch,
            };
            if (id == "play") button.HorizontalContentAlignment = HorizontalAlignment.Stretch;
            AutomationProperties.SetName(button, label);
            AutomationProperties.SetAutomationId(button, $"tray.course.{id}[{index}]");
            button.Click += (_, _) => action();
            return button;
        }
    }
}
#endif
