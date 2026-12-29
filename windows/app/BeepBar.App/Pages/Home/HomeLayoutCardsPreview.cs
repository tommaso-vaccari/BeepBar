#if DEBUG
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

internal sealed partial class HomePreview
{
    // WinHomeStriscia, WinHomeRighe and WinHomeGriglia share course data, but
    // place the artwork, status and playback controls differently.
    private FrameworkElement BuildHomeLayoutCard(Course course, int index, HomeLayoutMode mode)
    {
        string color = CourseColor(course);
        var tint = ((SolidColorBrush)HomeArtworkBrush(course)).Color;
        var surface = ((SolidColorBrush)Brush("BbLayerSolidBrush")).Color;
        var background = new LinearGradientBrush
        {
            StartPoint = new Windows.Foundation.Point(0, 0), EndPoint = new Windows.Foundation.Point(1, 1),
        };
        background.GradientStops.Add(new GradientStop { Offset = 0, Color = Blend(surface, tint, .17) });
        background.GradientStops.Add(new GradientStop { Offset = 1, Color = Blend(surface, tint, .05) });
        var card = new Border
        {
            Background = background, BorderBrush = new SolidColorBrush(Blend(surface, tint, .22)),
            BorderThickness = new Thickness(1), CornerRadius = Radius,
        };
        AutomationProperties.SetAutomationId(card, $"home.course[{index}]");

        Button Open(FrameworkElement content)
        {
            var button = new Button
            {
                Content = content, Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(), Padding = new Thickness(),
                HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch,
            };
            AutomationProperties.SetName(button, course.Name);
            button.Click += (_, _) => SelectCourse(course.CourseId);
            return button;
        }
        bool hasNext = course.NextTitle is not null;
        var target = HomeNextLesson(course);
        bool done = hasNext && CourseLessonDone(course, target);
        int watched = course.Histogram.Count(segment => segment.Watched >= 1);
        if (done && target.Progress < 100) watched = Math.Min(watched + 1, course.Histogram.Length);
        var (statusKey, statusInk) = course.Status is null ? (null, null) : CourseStatus(course.Status);
        string courseName = course.CourseId == 103 ? course.Name : course.ShortName;
        string remaining = Count("to_watch_bb659b", Math.Max(0, course.ToWatch - (done ? 1 : 0)));
        string markLabel = done ? S("undo_the_last_lesson_marked_as_done_985595") : Format("attended_in_class_mark_as_done_58c3d9", target.Title);
        string playTitle = S(target.Progress > 0 ? "resume_2f25ef" : "start_3abbe1");

        TextBlock Status() => Text(statusKey is null ? string.Empty : $"● {S(statusKey)}",
            "BbCaptionTextStyle", secondary: true, color: statusInk);

        Button Playback(bool iconOnly = false)
        {
            double size = iconOnly ? 40 : 26;
            var dot = new Border
            {
                Width = size, Height = size, CornerRadius = new CornerRadius(size / 2), Background = HomeArtworkBrush(course),
                VerticalAlignment = VerticalAlignment.Center,
                BorderThickness = new Thickness(1),
                BorderBrush = iconOnly ? new SolidColorBrush(Blend(tint, WhitePlaybackGlyph.Color, .24)) : Brush("BbFill2Brush"),
                Child = PreviewPlayGlyph(WhitePlaybackGlyph),
            };
            var label = Text(playTitle, "BbCaptionStrongTextStyle");
            label.TextTrimming = TextTrimming.CharacterEllipsis;
            var progress = Text(target.Progress > 0 ? $"{target.Progress}%" : Duration(target.Minutes),
                "BbCaptionTextStyle", secondary: true);
            var button = new Button
            {
                Content = iconOnly ? dot : TrayRow(dot, label, mode == HomeLayoutMode.Strip ? progress : null, 32),
                Background = iconOnly ? new SolidColorBrush(Colors.Transparent) : Brush("BbSurface2Brush"),
                BorderThickness = new Thickness(), Padding = iconOnly ? new Thickness(0) : new Thickness(4, 0, 6, 0),
                Height = iconOnly ? size : 32, CornerRadius = Radius,
                HorizontalContentAlignment = HorizontalAlignment.Stretch, IsEnabled = !done,
            };
            if (!iconOnly && mode == HomeLayoutMode.Strip)
                button.SizeChanged += (_, e) => progress.Visibility = e.NewSize.Width < 112 ? Visibility.Collapsed : Visibility.Visible;
            AutomationProperties.SetAutomationId(button, $"home.course.play[{index}]");
            AutomationProperties.SetName(button, $"{playTitle} {course.NextTitle}");
            button.Click += (_, _) => OpenHomeNextLesson(course);
            return button;
        }

        Button Attendance()
        {
            var label = Text(done ? S("undo_524dfc") : $"✓ {S("in_class_ebe6a9")}", "BbCaptionStrongTextStyle", color: "BbOkInkBrush");
            var button = new Button
            {
                Content = label, Height = 32, Padding = new Thickness(8, 0, 8, 0),
                BorderThickness = new Thickness(0), Background = Brush("BbOkBackgroundBrush"), CornerRadius = Radius,
            };
            AutomationProperties.SetAutomationId(button, $"home.course.attendance[{index}]");
            AutomationProperties.SetName(button, markLabel);
            button.Click += (_, _) => SetCourseLessonDone(course, target, !done);
            return button;
        }

        FrameworkElement Ring(bool onCover)
        {
            double size = onCover ? 46 : 42;
            var ring = new Grid { Width = size, Height = size, VerticalAlignment = VerticalAlignment.Center };
            if (onCover)
                ring.Children.Add(new Border { CornerRadius = new CornerRadius(size / 2), Background = Brush("BbLayerSolidBrush") });
            double progress = watched * 100d / Math.Max(1, course.Histogram.Length);
            ring.Children.Add(new ProgressRing { IsIndeterminate = false, Value = progress, Width = size - 4, Height = size - 4,
                Foreground = Brush(color), Background = Brush("BbFill2Brush"), IsTabStop = false });
            var count = Text($"{watched}/{course.Histogram.Length}", "BbCaptionStrongTextStyle");
            count.TextTrimming = TextTrimming.None;
            ring.Children.Add(new Viewbox
            {
                Width = size - 12, Height = size - 12, StretchDirection = StretchDirection.DownOnly,
                HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Child = count,
            });
            return ring;
        }

        TextBlock Name()
        {
            var name = Text(courseName, "BbBodyStrongTextStyle");
            name.TextTrimming = TextTrimming.CharacterEllipsis;
            return name;
        }

        if (mode == HomeLayoutMode.Rows)
        {
            card.MinHeight = 68;
            card.MaxHeight = 72;
            card.Padding = new Thickness(9, 0, 6, 0);
            var row = new Grid { ColumnSpacing = 8 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var identity = new Grid { ColumnSpacing = 10, VerticalAlignment = VerticalAlignment.Center };
            identity.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            identity.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var art = new Border { Width = 40, Height = 40, CornerRadius = Radius, Child = BuildHomeCourseArtwork(course) };
            identity.Children.Add(art);
            var status = Status();
            var histogram = BuildHistogram(course, 12);
            histogram.Width = 80;
            var rowLabels = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
            rowLabels.Children.Add(TrayRow(null, Name(), status, 20));
            rowLabels.Children.Add(TrayRow(null, Text(remaining, "BbCaptionTextStyle", secondary: true), histogram, 16));
            rowLabels.SizeChanged += (_, e) =>
            {
                status.Visibility = e.NewSize.Width < 147 ? Visibility.Collapsed : Visibility.Visible;
                histogram.Visibility = e.NewSize.Width < 147 ? Visibility.Collapsed : Visibility.Visible;
            };
            Grid.SetColumn(rowLabels, 1);
            identity.Children.Add(rowLabels);
            var open = Open(identity);
            AutomationProperties.SetAutomationId(open, $"home.course.open[{index}]");
            row.Children.Add(open);
            if (hasNext)
            {
                var play = Playback();
                play.Width = 88;
                play.VerticalAlignment = VerticalAlignment.Center;
                Grid.SetColumn(play, 1);
                row.Children.Add(play);
                var actions = new MenuFlyout();
                actions.Items.Add(new MenuFlyoutItem { Text = markLabel });
                ((MenuFlyoutItem)actions.Items[0]).Click += (_, _) => SetCourseLessonDone(course, target, !done);
                open.ContextFlyout = actions;
            }
            card.Child = row;
            return card;
        }

        bool strip = mode == HomeLayoutMode.Strip;
        var layout = new Grid { RowSpacing = 8 };
        layout.RowDefinitions.Add(new RowDefinition
        {
            Height = strip ? new GridLength(104) : new GridLength(1, GridUnitType.Star),
        });
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        card.Padding = new Thickness(6);
        if (!strip) card.MinHeight = 214;
        var cover = new Grid { MinHeight = strip ? 104 : 90 };
        var openArt = Open(BuildHomeCourseArtwork(course));
        openArt.IsTabStop = false;
        cover.Children.Add(openArt);
        if (course.Mark > 0)
        {
            var badge = Badge(Count("new_03adbb", course.Mark), "BbNewBrush", "BbOnAccentBrush");
            badge.HorizontalAlignment = HorizontalAlignment.Left;
            badge.VerticalAlignment = VerticalAlignment.Top;
            badge.Margin = new Thickness(8);
            badge.IsHitTestVisible = false;
            cover.Children.Add(badge);
        }
        if (strip && course.Histogram.Length != 0)
        {
            var ring = Ring(onCover: true);
            ring.Margin = new Thickness(8);
            ring.HorizontalAlignment = HorizontalAlignment.Right;
            ring.VerticalAlignment = VerticalAlignment.Top;
            ring.IsHitTestVisible = false;
            cover.Children.Add(ring);
        }
        else if (!strip && hasNext)
        {
            var play = Playback(iconOnly: true);
            play.HorizontalAlignment = HorizontalAlignment.Right;
            play.VerticalAlignment = VerticalAlignment.Bottom;
            play.Margin = new Thickness(8);
            cover.Children.Add(play);
            var attendance = Attendance();
            attendance.HorizontalAlignment = HorizontalAlignment.Right;
            attendance.VerticalAlignment = VerticalAlignment.Top;
            attendance.Margin = new Thickness(8);
            attendance.Opacity = done ? 1 : 0;
            cover.Children.Add(attendance);
            card.PointerEntered += (_, _) => attendance.Opacity = 1;
            card.PointerExited += (_, _) => { if (!done && attendance.FocusState == FocusState.Unfocused) attendance.Opacity = 0; };
            attendance.GotFocus += (_, _) => attendance.Opacity = 1;
            attendance.LostFocus += (_, _) => { if (!done) attendance.Opacity = 0; };
        }
        layout.Children.Add(cover);
        var words = new StackPanel { Spacing = strip ? 3 : 7 };
        words.Children.Add(Name());
        var watch = Text(remaining, "BbCaptionTextStyle", secondary: true);
        if (strip)
        {
            var meta = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7 };
            meta.Children.Add(Status());
            meta.Children.Add(watch);
            meta.SizeChanged += (_, e) => meta.Orientation = e.NewSize.Width < 189 ? Orientation.Vertical : Orientation.Horizontal;
            words.Children.Add(meta);
        }
        else
        {
            var summary = new StackPanel { Spacing = 2, Children = { watch, Status() } };
            words.Children.Add(TrayRow(course.Histogram.Length > 0 ? Ring(onCover: false) : null, summary, null, 42));
        }
        var name = Open(words);
        AutomationProperties.SetAutomationId(name, $"home.course.open[{index}]");
        name.Margin = new Thickness(6, 0, 6, 0);
        Grid.SetRow(name, 1);
        layout.Children.Add(name);
        if (strip && hasNext)
        {
            var play = Playback();
            play.HorizontalAlignment = HorizontalAlignment.Stretch;
            var playback = TrayRow(null, play, Attendance(), 32);
            playback.ColumnSpacing = 6;
            Grid.SetRow(playback, 2);
            layout.Children.Add(playback);
        }
        card.Child = layout;
        return card;
    }
}
#endif
