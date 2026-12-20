#if DEBUG
using System.Diagnostics;
using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;

namespace BeepBar.App;

internal sealed partial class HomePreview
{
    private static readonly double[] PlaybackSpeeds = [1, 1.25, 1.5, 1.75, 2];
    private static readonly Windows.UI.Color MediaBackdrop = Windows.UI.Color.FromArgb(255, 6, 6, 10); // win.css .pfull
    private readonly Dictionary<(long Course, int Lesson), double> previewPositions = [];
    private readonly Grid fullPlayer = new() { Visibility = Visibility.Collapsed };
    private Window? previewWindow;
    private AppWindowPresenter? previousPresenter;
    private Course? lectureCourse;
    private CourseLesson? lecture;
    private DispatcherTimer? playbackTimer;
    private long playbackTick;
    private bool lecturePlaying;
    private bool capturePlayer;
    private int playbackSpeed = 2;
    private int playbackAudio = 1;
    private Action? refreshPlayback;
    private ResourceDictionary SlidePalette => (ResourceDictionary)navigation.Resources.MergedDictionaries[0].ThemeDictionaries["Light"];
    private Brush OnMedia => (Brush)SlidePalette["BbOnAccentBrush"];

    private void OpenLecture(Course course, CourseLesson lesson, bool play = false)
    {
        playbackTimer?.Stop();
        lectureCourse = course;
        lecture = lesson;
        if (!previewPositions.ContainsKey((course.CourseId, lesson.Number)))
        {
            double position = IsSampleLecture(course, lesson) ? 3571
                : lesson.Progress == 100 ? 0 : lesson.Minutes * 60 * lesson.Progress / 100.0;
            previewPositions.Add((course.CourseId, lesson.Number), position);
        }
        lecturePlaying = play;
        currentView = View.Lecture;
        pageTitle.Text = $"{course.ShortName} › {S("lesson_46a4df")} {lesson.Number}";
        resultsTitle.Text = Day(lesson.Date, "ddd d MMM");
        pageScroll?.ChangeView(null, 0, null, disableAnimation: true);
        Render();
    }

    private static bool IsSampleLecture(Course course, CourseLesson lesson) => course.CourseId == 101 && lesson.Number == 15;

    private void OpenSampleLecture(bool player)
    {
        Course course = fixture.Cards[0];
        CourseLesson[] lessons = ReadCourseLessons(course);
        if (lessons.Length == 0) { Select(View.Home); return; }
        OpenLecture(course, lessons.FirstOrDefault(x => x.Number == 15) ?? lessons[0], play: true);
        if (player) ShowFullPlayer();
    }

    private void OpenSavedLecture(WatchlistEntry entry)
    {
        if (entry.CourseId is not long id || entry.Number is not int number || !courses.TryGetValue(id, out var course)) return;
        var lesson = ReadCourseLessons(course).FirstOrDefault(candidate => candidate.Number == number)
            ?? new CourseLesson(number, entry.Title, entry.Date, entry.Minutes ?? 90, entry.Progress ?? 0);
        OpenLecture(course, lesson, play: true);
    }

    private void LeaveLecture()
    {
        playbackTimer?.Stop();
        lecturePlaying = false;
        refreshPlayback = null;
        fullPlayer.Visibility = Visibility.Collapsed;
        fullPlayer.Children.Clear();
        if (previousPresenter is not { } presenter || previewWindow is null) return;
        previousPresenter = null;
        previewWindow.AppWindow.SetPresenter(presenter);
    }

    private void ShowFullPlayer()
    {
        if (currentView != View.Lecture || fullPlayer.Visibility == Visibility.Visible) return;
        if (!capturePlayer && previewWindow is not null)
        {
            previousPresenter = previewWindow.AppWindow.Presenter;
            previewWindow.AppWindow.SetPresenter(AppWindowPresenterKind.FullScreen);
        }
        fullPlayer.Visibility = Visibility.Visible;
        RenderLecture();
    }

    private void ExitFullPlayer()
    {
        if (fullPlayer.Visibility != Visibility.Visible) return;
        bool wasPlaying = lecturePlaying;
        LeaveLecture();
        lecturePlaying = wasPlaying;
        RenderLecture();
    }

    private void RenderLecture()
    {
        if (lectureCourse is not { } course || lecture is not { } lesson) return;
        playbackTimer?.Stop();
        if (fullPlayer.Visibility == Visibility.Visible)
        {
            fullPlayer.Children.Clear();
            fullPlayer.Children.Add(BuildFullPlayer(course, lesson));
        }
        else
        {
            secondaryPage.Content = BuildLecturePage(course, lesson);
        }
        UpdatePlaybackClock();
    }

    private Grid BuildLecturePage(Course course, CourseLesson lesson)
    {
        var layout = new Grid { ColumnSpacing = 12 };
        layout.ColumnDefinitions.Add(new ColumnDefinition());
        layout.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(336) });
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var content = new StackPanel { Spacing = 12 };
        var video = new Grid();
        video.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        video.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var slide = LectureSlide(course, lesson, full: false);
        slide.Height = 376;
        video.Children.Add(slide);
        var controls = PlaybackControls(course, lesson, full: false);
        controls.Margin = new Thickness(12, 0, 12, 12);
        controls.VerticalAlignment = VerticalAlignment.Bottom;
        video.Children.Add(controls);
        var frame = new Border { CornerRadius = Radius, Child = video };
        AutomationProperties.SetAutomationId(frame, "lecture.video");
        frame.SizeChanged += (_, e) =>
        {
            double width = e.NewSize.Width;
            bool compact = width < 600;
            slide.Height = width * 9 / 16;
            Grid.SetRow(controls, compact ? 1 : 0);
            controls.Margin = compact ? new Thickness(0, 4, 0, 0) : new Thickness(12, 0, 12, 12);
        };
        content.Children.Add(frame);

        var metadata = new StackPanel { Spacing = 5 };
        var title = Text(LessonTitle(lesson), "BbSubtitleTextStyle");
        title.TextWrapping = TextWrapping.Wrap;
        AutomationProperties.SetAutomationId(title, "lecture.meta.title");
        metadata.Children.Add(title);
        var details = Text($"{course.ShortName} · {Day(lesson.Date, "ddd d MMM")} · {Duration(lesson.Minutes)}", "BbBodyTextStyle", secondary: true);
        details.TextWrapping = TextWrapping.Wrap;
        metadata.Children.Add(details);
        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        actions.Children.Add(LessonDoneButton(course, lesson, "lecture.meta.button[0]"));
        actions.Children.Add(LessonWatchlistButton(course, lesson, "lecture.meta.button[1]"));
        var meta = ResponsiveHeader(metadata, actions, 580, 12);
        meta.SizeChanged += (_, e) => actions.Orientation = e.NewSize.Width < 280 ? Orientation.Vertical : Orientation.Horizontal;
        AutomationProperties.SetAutomationId(meta, "lecture.meta");
        content.Children.Add(meta);
        content.Children.Add(LectureMaterials(course, lesson));
        layout.Children.Add(content);

        var next = LectureUpcoming(course, lesson);
        Grid.SetColumn(next, 1);
        layout.Children.Add(next);
        layout.SizeChanged += (_, e) =>
        {
            bool stacked = e.NewSize.Width < 860;
            layout.ColumnDefinitions[1].Width = new GridLength(stacked ? 0 : 336);
            layout.ColumnSpacing = stacked ? 0 : 12;
            layout.RowSpacing = stacked ? 12 : 0;
            Grid.SetRow(next, stacked ? 1 : 0);
            Grid.SetColumn(next, stacked ? 0 : 1);
        };
        return layout;
    }

    private Grid BuildFullPlayer(Course course, CourseLesson lesson)
    {
        var page = new Grid { Background = new SolidColorBrush(MediaBackdrop), RequestedTheme = ElementTheme.Dark };
        var header = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12 };
        var close = new Button { Content = $"‹  {S("exit_full_screen_62c7eb")}" };
        close.Click += (_, _) => ExitFullPlayer();
        header.Children.Add(close);
        var title = Text(LessonTitle(lesson), "BbBodyStrongTextStyle");
        title.Foreground = OnMedia;
        title.VerticalAlignment = VerticalAlignment.Center;
        header.Children.Add(title);
        var top = TrayRow(null, header, LessonWatchlistButton(course, lesson, "player.watchlist"), 40);
        top.VerticalAlignment = VerticalAlignment.Top;
        top.Margin = new Thickness(20, 8, 20, 0);
        AutomationProperties.SetAutomationId(top, "player.top");
        var slide = LectureSlide(course, lesson, full: true);
        slide.Margin = new Thickness(240, 64, 240, 112);
        AutomationProperties.SetAutomationId(slide, "player.slide");
        page.Children.Add(slide);
        page.Children.Add(top);

        var upcoming = ReadCourseLessons(course).FirstOrDefault(next => next.Number > lesson.Number && !CourseLessonDone(course, next));
        if (upcoming is not null)
        {
            var nextTitle = Text(LessonTitle(upcoming), "BbCaptionStrongTextStyle");
            nextTitle.Foreground = OnMedia;
            nextTitle.TextWrapping = TextWrapping.Wrap;
            var next = new Button
            {
                Content = nextTitle,
                MaxWidth = 220, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(0, 64, 20, 0), Background = Brush("BbAccentBrush"),
            };
            next.Click += (_, _) => OpenLecture(course, upcoming, play: true);
            page.Children.Add(next);
            page.SizeChanged += (_, e) => next.Visibility = e.NewSize.Width >= 1150 ? Visibility.Visible : Visibility.Collapsed;
        }
        var controls = PlaybackControls(course, lesson, full: true);
        controls.MaxWidth = 860;
        controls.Margin = new Thickness(20, 0, 20, 24);
        controls.VerticalAlignment = VerticalAlignment.Bottom;
        page.Children.Add(controls);
        page.SizeChanged += (_, e) =>
        {
            double inset = Math.Clamp((e.NewSize.Width - 960) / 2, 12, 240);
            slide.Margin = new Thickness(inset, 64, inset, e.NewSize.Width < 760 ? 146 : 112);
            title.MaxWidth = Math.Max(0, e.NewSize.Width - 360);
            title.Visibility = e.NewSize.Width >= 580 ? Visibility.Visible : Visibility.Collapsed;
        };
        return page;
    }

    private FrameworkElement LectureSlide(Course course, CourseLesson lesson, bool full)
    {
        var theme = SlidePalette;
        Brush ink = (Brush)theme["BbLabelBrush"];
        Brush quiet = (Brush)theme["BbSecondaryBrush"];
        Brush accent = (Brush)theme[CourseColor(course)];
        var surface = new Grid { Background = (Brush)theme["BbLayerSolidBrush"] };
        var body = new StackPanel
        {
            Width = full ? 700 : 562,
            Spacing = full ? 20 : 12,
            Margin = new Thickness(full ? 0 : 8, 5, 0, full ? 0 : 34),
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Center,
        };
        var number = Text($"{course.ShortName} · {S("lesson_46a4df")} {lesson.Number}", "BbCaptionStrongTextStyle");
        number.Foreground = accent;
        body.Children.Add(number);
        var title = Text(lesson.Title, "BbPageTitleTextStyle");
        title.Foreground = ink;
        title.TextWrapping = TextWrapping.Wrap;
        body.Children.Add(title);
        if (IsSampleLecture(course, lesson))
        {
            var caption = Text(culture.TwoLetterISOLanguageName == "it"
                ? "Con il momentum le oscillazioni lungo le direzioni ripide si smorzano e la discesa accelera lungo la valle."
                : "Momentum dampens oscillations in steep directions and accelerates descent along the valley.", "BbCaptionTextStyle");
            caption.Foreground = quiet;
            caption.TextWrapping = TextWrapping.Wrap;
            var graphic = new Canvas { Width = 214, Height = 118 };
            for (int i = 0; i < 3; i++)
            {
                var ellipse = new Ellipse
                {
                    Width = 50 + i * 36, Height = 16 + i * 16, Stroke = quiet, Opacity = 0.3,
                    RenderTransform = new RotateTransform { Angle = -22, CenterX = 25 + i * 18, CenterY = 8 + i * 8 },
                };
                Canvas.SetLeft(ellipse, 139 - ellipse.Width / 2);
                Canvas.SetTop(ellipse, 64 - ellipse.Height / 2);
                graphic.Children.Add(ellipse);
            }
            graphic.Children.Add(LectureTrace(quiet, 0.4, dashed: true,
                new(25, 24), new(52, 97), new(67, 39), new(90, 84), new(103, 53), new(121, 76), new(132, 62), new(139, 64)));
            graphic.Children.Add(LectureTrace(accent, 1, dashed: false, new(25, 24), new(56, 79), new(86, 70), new(139, 64)));
            var dot = new Ellipse { Width = 7, Height = 7, Fill = accent };
            Canvas.SetLeft(dot, 135.5);
            Canvas.SetTop(dot, 60.5);
            graphic.Children.Add(dot);
            var middle = TrayRow(graphic, caption, null, 132);
            caption.MaxWidth = full ? 338 : 270;
            caption.HorizontalAlignment = HorizontalAlignment.Left;
            body.Children.Add(middle);
            var equation = Text("xₖ₊₁ = xₖ − η ∇f(xₖ) + β (xₖ − xₖ₋₁)", "BbHeadingTextStyle");
            equation.FontFamily = new FontFamily("Cambria Math");
            equation.Foreground = ink;
            body.Children.Add(equation);
        }
        var scaled = new Viewbox { Stretch = Stretch.Uniform, Child = body, Margin = new Thickness(16), StretchDirection = StretchDirection.DownOnly };
        surface.Children.Add(scaled);
        return surface;
    }

    private static Polyline LectureTrace(Brush brush, double opacity, bool dashed, params Point[] points)
    {
        var line = new Polyline { Stroke = brush, StrokeThickness = dashed ? 1.5 : 2.5, Opacity = opacity };
        if (dashed) line.StrokeDashArray = new DoubleCollection { 2, 2 };
        foreach (Point point in points) line.Points.Add(point);
        return line;
    }

    private Border LectureMaterials(Course course, CourseLesson lesson)
    {
        var rows = new StackPanel { Spacing = 2 };
        rows.Children.Add(Text(S("materials_for_this_lesson_e5d8cd"), "BbSubtitleTextStyle"));
        var materials = ReadCourseMaterials(course).Where(file => !materialEdits.IsExcluded(MaterialId(course.CourseId, file)));
        var files = IsSampleLecture(course, lesson)
            ? materials.Where(file => file.Name.StartsWith("Lecture 15", StringComparison.Ordinal)
                || file.Name.StartsWith("Lab 06", StringComparison.Ordinal) || file.Name == "Appunti L15.md")
            : materials.Where(file => file.Name.Contains($"Lecture {lesson.Number:00}", StringComparison.Ordinal));
        var quickLookFiles = files.ToArray();
        int index = 0;
        foreach (CourseMaterial file in quickLookFiles)
        {
            var id = MaterialId(course.CourseId, file);
            string title = materialEdits.Name(id);
            string folder = materialEdits.Folder(id);
            var row = new Button
            {
                Content = Row(new SymbolIcon(Symbol.Document) { Width = 28, Foreground = Brush("BbAccentBrush") },
                    title, $"{folder} · {file.Size}", rowHeight: 50),
                Padding = new Thickness(0), BorderThickness = new Thickness(0),
                HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Background = new SolidColorBrush(Colors.Transparent),
            };
            row.Click += (_, _) => OpenCourseMaterialPreview(course, file, quickLookFiles, row);
            AutomationProperties.SetName(row, title);
            AutomationProperties.SetAutomationId(row, $"lecture.materials.row[{index++}]");
            rows.Children.Add(row);
        }
        if (index == 0) ShowEmpty(rows, "no_results_769bd0");
        return Surface(rows, "lecture.materials");
    }

    private Border LectureUpcoming(Course course, CourseLesson lesson)
    {
        var rows = new StackPanel { Spacing = 2 };
        var header = Text(S("next_lessons_87f451"), "BbHeadingTextStyle");
        header.Margin = new Thickness(0, 0, 0, 9);
        rows.Children.Add(header);
        int index = 0;
        foreach (CourseLesson upcoming in ReadCourseLessons(course)
            .Where(item => item.Number > lesson.Number && !CourseLessonDone(course, item)))
        {
            var button = new Button
            {
                Content = Row(new SymbolIcon(Symbol.Play) { Width = 28 }, $"{upcoming.Number} · {upcoming.Title}",
                    Day(upcoming.Date, "ddd d MMM"), Text(Duration(upcoming.Minutes), "BbCaptionTextStyle", secondary: true), rowHeight: 48),
                HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(0), BorderThickness = new Thickness(0), Background = new SolidColorBrush(Colors.Transparent),
            };
            button.Click += (_, _) => OpenLecture(course, upcoming, play: true);
            AutomationProperties.SetName(button, LessonTitle(upcoming));
            AutomationProperties.SetAutomationId(button, $"lecture.upNext.row[{index++}]");
            rows.Children.Add(button);
        }
        if (index == 0) ShowEmpty(rows, "no_results_769bd0");
        return Surface(rows, "lecture.upNext");
    }

    private string LessonTitle(CourseLesson lesson) => $"{S("lesson_46a4df")} {lesson.Number} · {lesson.Title}";

    private Button LessonDoneButton(Course course, CourseLesson lesson, string id)
    {
        bool done = CourseLessonDone(course, lesson);
        var button = new Button { Content = $"✓  {S(done ? "done_e41fd4" : "mark_as_done_fa58b8")}" };
        button.Click += (_, _) => SetCourseLessonDone(course, lesson, !done);
        AutomationProperties.SetAutomationId(button, id);
        return button;
    }

    private Button LessonWatchlistButton(Course course, CourseLesson lesson, string id)
    {
        string lessonId = $"l{course.CourseId}-{lesson.Number}";
        bool saved = watchlist.Any(entry => entry.Id == lessonId);
        var button = new Button { Content = S(saved ? "in_watchlist_7f5322" : "add_to_watchlist_1611e5") };
        button.Click += (_, _) =>
        {
            if (saved)
            {
                watchlist.RemoveAll(entry => entry.Id == lessonId);
                completedLessons.Remove(lessonId);
                if (lastCompletedLesson?.Id == lessonId) lastCompletedLesson = null;
                UpdateWatchlistBadge();
            }
            else QueueCourseLesson(course, lesson);
            RenderLecture();
        };
        AutomationProperties.SetAutomationId(button, id);
        return button;
    }

    private FrameworkElement PlaybackControls(Course course, CourseLesson lesson, bool full)
    {
        var key = (course.CourseId, lesson.Number);
        double duration = lesson.Minutes * 60;
        var playback = new Grid { ColumnSpacing = 4, RowSpacing = 4, RequestedTheme = ElementTheme.Dark };
        playback.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        playback.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        for (int i = 0; i < 3; i++) playback.ColumnDefinitions.Add(new ColumnDefinition { Width = i == 1 ? new GridLength(1, GridUnitType.Star) : GridLength.Auto });

        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        var play = TrayButton(Symbol.Play, S("play_15ccab"), TogglePlayback, 32);
        buttons.Children.Add(play);
        buttons.Children.Add(TrayButton(Symbol.Back, S("back_10_seconds_c8b727"), () => SeekPreview(-10), 32));
        buttons.Children.Add(TrayButton(Symbol.Forward, S("forward_10_seconds_af4783"), () => SeekPreview(10), 32));
        playback.Children.Add(buttons);

        var elapsed = Text(string.Empty, "BbCaptionStrongTextStyle");
        elapsed.Foreground = OnMedia;
        var position = new Slider { Minimum = 0, Maximum = duration, Value = previewPositions[key], StepFrequency = 1, MinWidth = 28 };
        bool updatingPosition = false;
        position.ValueChanged += (_, e) =>
        {
            if (updatingPosition) return;
            previewPositions[key] = e.NewValue;
            elapsed.Text = PlaybackTime(e.NewValue);
        };
        AutomationProperties.SetName(position, culture.TwoLetterISOLanguageName == "it" ? "Posizione" : "Position");
        var total = Text(PlaybackTime(duration), "BbCaptionStrongTextStyle");
        total.Foreground = OnMedia;
        var timeline = TrayRow(elapsed, position, total, 32);
        timeline.ColumnSpacing = 6;
        Grid.SetColumn(timeline, 1);
        playback.Children.Add(timeline);

        var options = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
        var speed = new Button { MinWidth = 44, Padding = new Thickness(7, 0, 7, 0) };
        speed.Click += (_, _) =>
        {
            playbackSpeed = (playbackSpeed + 1) % PlaybackSpeeds.Length;
            speed.Content = $"{PlaybackSpeeds[playbackSpeed].ToString(culture)}×";
        };
        speed.Content = $"{PlaybackSpeeds[playbackSpeed].ToString(culture)}×";
        options.Children.Add(speed);
        var audio = new DropDownButton { Padding = new Thickness(8, 0, 8, 0) };
        var audioLabels = new[] { S("enhanced_audio_36889d"), S("leveled_voice_fa531e"), S("isolated_voice_ae0eaa") };
        audio.Content = audioLabels[playbackAudio];
        var modes = new MenuFlyout();
        for (int i = 0; i < audioLabels.Length; i++)
        {
            int mode = i;
            var item = new MenuFlyoutItem { Text = audioLabels[mode] };
            item.Click += (_, _) => { playbackAudio = mode; audio.Content = audioLabels[mode]; };
            modes.Items.Add(item);
        }
        audio.Flyout = modes;
        options.Children.Add(audio);
        if (full) options.Children.Add(LessonDoneButton(course, lesson, "player.done"));
        else options.Children.Add(TrayButton(Symbol.FullScreen, S("full_screen_aa85dd"), ShowFullPlayer, 32));
        Grid.SetColumn(options, 2);
        playback.Children.Add(options);
        playback.SizeChanged += (_, e) =>
        {
            bool compact = e.NewSize.Width < (full ? 760 : 580);
            Grid.SetColumn(options, compact ? 0 : 2);
            Grid.SetColumnSpan(options, compact ? 3 : 1);
            Grid.SetRow(options, compact ? 1 : 0);
            audio.Visibility = e.NewSize.Width < 256 ? Visibility.Collapsed : Visibility.Visible;
        };
        refreshPlayback = () =>
        {
            updatingPosition = true;
            try { position.Value = previewPositions[key]; }
            finally { updatingPosition = false; }
            elapsed.Text = PlaybackTime(previewPositions[key]);
            play.Content = new SymbolIcon(lecturePlaying ? Symbol.Pause : Symbol.Play);
            AutomationProperties.SetName(play, S(lecturePlaying ? "pause_400251" : "play_15ccab"));
        };
        refreshPlayback();
        var panel = new Border
        {
            Child = playback, CornerRadius = Radius, Padding = new Thickness(8),
            MinHeight = full ? 56 : 52,
            Background = new SolidColorBrush(Blend(MediaBackdrop, ((SolidColorBrush)OnMedia).Color, 0.07)) { Opacity = full ? 1 : 0.82 },
        };
        AutomationProperties.SetAutomationId(panel, full ? "player.controls" : "lecture.video.controls");
        return panel;
    }

    private void SeekPreview(int seconds)
    {
        if (lectureCourse is not { } course || lecture is not { } lesson) return;
        var key = (course.CourseId, lesson.Number);
        previewPositions[key] = Math.Clamp(previewPositions[key] + seconds, 0, lesson.Minutes * 60);
        refreshPlayback?.Invoke();
    }

    private void TogglePlayback()
    {
        if (currentView != View.Lecture) return;
        lecturePlaying = !lecturePlaying;
        refreshPlayback?.Invoke();
        UpdatePlaybackClock();
    }

    private void UpdatePlaybackClock()
    {
        playbackTimer?.Stop();
        if (!lecturePlaying || capturePlayer || previewWindow?.AppWindow.IsVisible != true) return;
        if (playbackTimer is null)
        {
            playbackTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
            playbackTimer.Tick += AdvancePreviewPlayback;
        }
        playbackTick = Stopwatch.GetTimestamp();
        playbackTimer.Start();
    }

    private void AdvancePreviewPlayback(object? sender, object args)
    {
        if (lectureCourse is not { } course || lecture is not { } lesson || previewWindow?.AppWindow.IsVisible != true)
        {
            playbackTimer?.Stop();
            return;
        }
        var key = (course.CourseId, lesson.Number);
        long now = Stopwatch.GetTimestamp();
        double duration = lesson.Minutes * 60;
        previewPositions[key] = Math.Min(duration, previewPositions[key] + Stopwatch.GetElapsedTime(playbackTick, now).TotalSeconds * PlaybackSpeeds[playbackSpeed]);
        playbackTick = now;
        if (previewPositions[key] >= duration) { lecturePlaying = false; playbackTimer?.Stop(); }
        refreshPlayback?.Invoke();
    }

    private static string PlaybackTime(double seconds)
    {
        var time = TimeSpan.FromSeconds(Math.Max(0, seconds));
        return time.TotalHours >= 1 ? time.ToString(@"h\:mm\:ss") : time.ToString(@"m\:ss");
    }

    private void CheckLecturePreview()
    {
        OpenSampleLecture(player: false);
        if (lectureCourse is not { } course || lecture is not { } lesson || refreshPlayback is null || !lecturePlaying)
            throw new InvalidOperationException("The course did not open its sample lesson.");
        var key = (course.CourseId, lesson.Number);
        double saved = previewPositions[key];
        TogglePlayback();
        if (lecturePlaying) throw new InvalidOperationException("The preview player did not pause.");
        SeekPreview(-int.MaxValue);
        if (previewPositions[key] != 0) throw new InvalidOperationException("Seeking backwards left the playback range.");
        SeekPreview(10);
        if (previewPositions[key] != 10) throw new InvalidOperationException("The skip command did not advance ten seconds.");
        previewPositions[key] = saved;
        ShowFullPlayer();
        if (fullPlayer.Visibility != Visibility.Visible || fullPlayer.Children.Count != 1)
            throw new InvalidOperationException("The preview player did not open the full-screen layout.");
        ExitFullPlayer();
        if (previewPositions[key] != saved || fullPlayer.Visibility != Visibility.Collapsed)
            throw new InvalidOperationException("Exiting the full-screen layout changed the saved playback position.");
        Select(View.Home);
        if (currentView != View.Home || lecturePlaying)
            throw new InvalidOperationException("Returning to Home did not leave the preview player.");
    }
}
#endif
