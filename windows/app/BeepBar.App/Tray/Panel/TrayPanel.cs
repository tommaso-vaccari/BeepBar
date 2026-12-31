using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.System;

namespace BeepBar.App;

/// <summary>
/// The panel of the notification area icon (#479), drawn from a <see cref="PanelContent"/>. A section is made again only
/// when its values changed: a sync changes the header ten times a second and the rest seldom.
/// </summary>
internal sealed class TrayPanel
{
    public const double Width = 404; // win.css .pnl

    private readonly PanelSession _session;
    private readonly Func<string, string> _text;
    private readonly Grid _root = new();
    private readonly Border _header = new() { Margin = new Thickness(16, 16, 16, 12), MinHeight = 40 };
    private readonly Border _banner = new();
    private readonly Border _hero = new();
    private readonly Border _coursesHeader = new() { MinHeight = 32 };
    private readonly StackPanel _courses = new();
    private readonly ScrollViewer _scroll;
    private readonly Border _footer = new() { Margin = new Thickness(0, 16, 0, 0), MinHeight = 56, BorderThickness = new Thickness(0, 1, 0, 0), Padding = new Thickness(16, 0, 16, 0) };
    private TextBlock _subtitle = new();
    private PanelContent? _shown;
    private readonly TimerView? _timer;
    private Look _look;

    public FrameworkElement Root => _root;
    /// <summary>A section was made again, so the height may have changed.</summary>
    public event Action? Redrawn;

    /// <param name="timer">The study timer (#951), first under the header.</param>
    public TrayPanel(PanelSession session, Func<string, string> text, ElementTheme theme = ElementTheme.Default, TimerView? timer = null)
    {
        _root.RequestedTheme = theme; // before the first Look below
        (_session, _text) = (session, text);
        foreach (var height in new[] { GridLength.Auto, new GridLength(1, GridUnitType.Star), GridLength.Auto })
            _root.RowDefinitions.Add(new RowDefinition { Height = height });
        _scroll = new ScrollViewer
        {
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = new StackPanel { Spacing = 12, Margin = new Thickness(16, 0, 16, 0), Children = { _banner, _hero, _coursesHeader, _courses } },
        };
        Grid.SetRow(_scroll, 1);
        if (timer is not null)
        {
            ((StackPanel)_scroll.Content).Children.Insert(0, timer);
            timer.SizeChanged += (_, _) => Redrawn?.Invoke(); // the panel takes its height from its content
            (_timer = timer).Margin = new Thickness(0);
        }
        Grid.SetRow(_footer, 2);
        _root.Children.Add(_header);
        _root.Children.Add(_scroll);
        _root.Children.Add(_footer);
        AutomationProperties.SetName(_root, "BeepBar");
        Name(_root, "tray.panel");
        Name(_header, "tray.header");
        Name(_banner, "tray.banner");
        Name(_hero, "tray.next");
        Name(_coursesHeader, "tray.coursesHeader");
        Name(_courses, "tray.courses");
        Name(_footer, "tray.footer");

        var stop = new KeyboardAccelerator { Key = (VirtualKey)0xbe, Modifiers = VirtualKeyModifiers.Control }; // Ctrl+. as on the Mac
        stop.Invoked += (_, e) =>
        {
            if (_shown?.Model.Header is not { Button: PanelButton.Stop, ButtonEnabled: true }) return;
            e.Handled = true;
            _session.Perform(new(PanelCommand.Stop));
        };
        _root.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        _root.KeyboardAccelerators.Add(stop);

        _look = Look.Of(_root);
        Look.Follow(_root, Recolour);
        session.Changed += Show;
    }

    /// <summary>The colours changed. A panel that was made but never shown hears of no change of theme.</summary>
    public void Recolour()
    {
        var content = _shown;
        (_look, _shown) = (Look.Of(_root), null);
        if (content is not null) Show(content);
    }

    /// <summary>The panel is about to show: from the top, whatever was scrolled and focused the last time.</summary>
    public void Opening()
    {
        _timer?.Fold();
        _scroll.ChangeView(null, 0, null, disableAnimation: true);
        if (FocusedId() is not null) Focus("tray.sync", FocusState.Programmatic);
    }

    private void Show(PanelContent content)
    {
        var (old, model) = (_shown, content.Model);
        _shown = content;
        var focused = FocusedId();
        bool redrawn = false;

        if (old is null)
        {
            Color(_root);
            _footer.BorderBrush = _look.Brush("Hairline");
            _footer.Background = _look.Brush("Fill");
        }
        if (old?.Model.CanOpenFolder != model.CanOpenFolder) Draw(_footer, Footer(model.CanOpenFolder));
        // The progress is in the subtitle and moves ten times a second: a new Stop button each time would lose the click on it.
        if (old is not null && old.Model.Header with { Subtitle = model.Header.Subtitle } == model.Header) Subtitle(model.Header.Subtitle);
        else Draw(_header, Header(model.Header));
        if (old is not null && old.Model.Header.Title != model.Header.Title) Announce(model.Header.Title);
        if (old is null || old.Model.Banner != model.Banner) Draw(_banner, model.Banner is { } banner ? Banner(banner) : null);
        if (old is null || old.Model.Hero != model.Hero) Draw(_hero, model.Hero switch { PanelLesson lesson => Lesson(lesson), PanelSummary summary => Summary(summary), _ => null });
        if (old is null || (old.Model.CoursesDetail, old.Look.Grid) != (model.CoursesDetail, content.Look.Grid)) Draw(_coursesHeader, CoursesHeader(model.CoursesDetail, content.Look.Grid));
        if (old is null || (old.Expanded, old.Detail, old.Look) != (content.Expanded, content.Detail, content.Look) || !old.Model.Courses.SequenceEqual(model.Courses))
        {
            _courses.Children.Clear();
            Courses(content);
            redrawn = true;
        }
        // Nothing to list yet, unless the engine says that there are no courses.
        _courses.Visibility = _coursesHeader.Visibility = model.Courses.Count == 0 && model.Header.Tone == PanelTone.None ? Visibility.Collapsed : Visibility.Visible;
        if (!redrawn) return;
        if (focused is var (id, state)) Focus(id, state);
        Redrawn?.Invoke();

        void Draw(Border section, UIElement? drawn)
        {
            section.Child = drawn;
            section.Visibility = drawn is null ? Visibility.Collapsed : Visibility.Visible;
            redrawn = true;
        }
    }

    /// <summary>The boards' panel: the first tint of the design at the top of the acrylic.</summary>
    private void Color(Grid root)
    {
        if (_look.IsContrast) { root.Background = _look.Brush("Acrylic"); return; }
        var acrylic = _look.Brush("Acrylic").Color;
        root.Background = Look.Gradient(new(0, 0), new(0, 1),
            (0, Look.Mix(acrylic, _look.Brush("Tint1").Color, _look.IsDark ? .45 : .34)), (_look.IsDark ? .50 : .46, acrylic), (1, acrylic));
    }

    // ----- Sections -----

    private Grid Header(PanelHeader header)
    {
        FrameworkElement? status = header.Tone switch
        {
            PanelTone.Ok => Status(Look.Check(11, _look.OnFill), "Ok"),
            PanelTone.Warning => Status(Exclamation(), "Warn"),
            PanelTone.Paused => Status(Look.Icon("\uE769", 11, _look.IsDark ? _look.Brush("Surface2") : _look.OnFill), "Secondary"),
            PanelTone.Syncing => new ProgressRing { Width = 24, Height = 24, MinWidth = 0, MinHeight = 0, Foreground = _look.Brush("New"), IsTabStop = false },
            _ => null,
        };
        if (status is not null)
        {
            status.Margin = new Thickness(2, 0, 0, 0);
            AutomationProperties.SetAccessibilityView(status, AccessibilityView.Raw); // the title says the same
        }
        var texts = new Grid { ColumnSpacing = 6 };
        texts.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        texts.ColumnDefinitions.Add(new ColumnDefinition());
        var title = _look.Text(header.Title, "BodyStrongLarge");
        var subtitle = _subtitle = _look.Text("", "Caption", "Secondary");
        Subtitle(header.Subtitle);
        subtitle.Margin = new Thickness(0, 1, 0, 0);
        Grid.SetColumn(subtitle, 1);
        texts.Children.Add(title);
        texts.Children.Add(subtitle);
        texts.SizeChanged += (_, e) =>
        {
            // Large text in Windows, or a long title: the subtitle goes under it rather than away.
            title.MaxWidth = e.NewSize.Width;
            bool under = title.DesiredSize.Width > e.NewSize.Width - 60;
            if (texts.RowDefinitions.Count == (under ? 2 : 0)) return;
            texts.RowDefinitions.Clear();
            for (int i = 0; under && i < 2; i++) texts.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            Grid.SetColumnSpan(title, under ? 2 : 1);
            Grid.SetColumn(subtitle, under ? 0 : 1);
            Grid.SetColumnSpan(subtitle, under ? 2 : 1);
            Grid.SetRow(subtitle, under ? 1 : 0);
            Redrawn?.Invoke();
        };

        bool stop = header.Button == PanelButton.Stop;
        var button = _look.IconButton("\uE895", _text(stop ? "stop_syncing_bdfb67" : "sync_now_875b23"), stop ? "tray.stop" : "tray.sync", 36,
            () => _session.Perform(new(stop ? PanelCommand.Stop : PanelCommand.Sync)));
        if (stop) button.Content = Look.Icon("\uE73B", 10, _look.Brush("Label"));
        Look.Enable(button, header.ButtonEnabled);
        button.Margin = new Thickness(0, 0, -2, 0);
        var row = Look.Row(10, status, texts, button);
        return row;

        Border Status(FrameworkElement mark, string fill) => Look.Dot(24, _look.Brush(fill), mark);

        TextBlock Exclamation()
        {
            var mark = _look.Text("!", "BodyStrong");
            (mark.Foreground, mark.IsTextScaleFactorEnabled) = (_look.OnWarn, false);
            return mark;
        }
    }

    private void Subtitle(string text)
    {
        if (_subtitle.Text == text) return;
        _subtitle.Text = text;
        ToolTipService.SetToolTip(_subtitle, text.Length > 0 ? text : null); // long ones are cut
    }

    /// <summary>Narrator says that a sync started, ended or stopped, not how far it is.</summary>
    private void Announce(string title)
    {
        if (((Grid)_header.Child).Children.OfType<Button>().FirstOrDefault() is { } button)
            FrameworkElementAutomationPeer.CreatePeerForElement(button).RaiseNotificationEvent(AutomationNotificationKind.Other, AutomationNotificationProcessing.MostRecent, title, "tray.status");
    }

    private Button Banner(PanelBanner banner)
    {
        var texts = Look.Row(0, _look.Text(banner.Title, "CaptionStrong"), _look.Text($" · {banner.Subtitle}", "Caption", "Secondary"), null);
        var content = Look.Row(10, Look.Dot(8, _look.Brush("Warn")), texts,
            Look.Line(12, _look.Text(banner.Button, "CaptionStrong"), Look.Icon("\uE76C", 10, _look.Brush("Secondary"))));
        var button = Look.Filled(content, $"{banner.Title} · {banner.Subtitle}. {banner.Button}", "tray.banner.action", _look.Brush("Fill"),
            () => _session.Perform(banner.Action), _look.Brush("Fill2"), _look.Held);
        button.MinHeight = 36;
        button.Padding = new Thickness(12, 0, 10, 0);
        Stretch(button);
        ToolTipService.SetToolTip(button, $"{banner.Title} · {banner.Subtitle}");
        return button;
    }

    private Border Lesson(PanelLesson lesson)
    {
        var color = _look.Course(lesson.Hue);
        var fill = _look.CourseFill(lesson.Hue);
        var title = _look.Text(lesson.Title, "Heading");
        (title.TextWrapping, title.MaxLines) = (TextWrapping.Wrap, 2);
        var chip = new Border
        {
            Background = _look.CourseBadge(lesson.Hue), CornerRadius = Look.SmallRadius, Padding = new Thickness(6, 1, 6, 1), Child = _look.Text(lesson.Course, "CaptionStrong"),
        };
        ((TextBlock)chip.Child).Foreground = _look.CourseInk(lesson.Hue);
        var heading = new StackPanel { Spacing = 2, Children = { Look.Line(6, _look.Text(lesson.Eyebrow, "CaptionStrong", "Secondary"), chip), title } };
        var play = Look.Filled(Look.Icon(lesson.Fraction is null ? "\uE77B" : "\uF5B0", lesson.Fraction is null ? 16 : 13, _look.OnFill), lesson.Play.Label, "tray.next.play", fill, () => _session.Perform(lesson.Play.Action));
        Look.Round(play, 48);
        Look.Lift(play);
        ToolTipService.SetToolTip(play, lesson.Play.Label);
        // The picture and the title are the course: a click opens it, as on the Mac.
        var open = _look.Plain(Look.Row(12, CourseArtwork.Tile(_look, lesson.CourseId, lesson.Course, lesson.Hue, 56, 8, isPale: true), heading, null), lesson.OpenLabel, "tray.next.open", () => _session.Perform(new(PanelCommand.OpenCourse, lesson.CourseId)));
        open.MinHeight = 65;
        Stretch(open);
        var top = Look.Row(12, null, open, play);

        var body = new StackPanel { Spacing = 12, Children = { top } };
        if (lesson.Fraction is { } fraction)
        {
            var progress = _look.Track(fraction, fill, 5);
            AutomationProperties.SetName(progress, $"{_text("lesson_progress_cd4830")}, {fraction:P0}");
            Name(progress, "tray.next.progress");
            body.Children.Add(progress);
        }
        var bottom = Look.Row(12, null, _look.Text(lesson.Subtitle, "Caption", "Secondary"), lesson.Mark is { } mark ? Mark(mark, "tray.next.done", "BodyStrong", 36) : null);
        bottom.MinHeight = 28;
        body.Children.Add(bottom);
        return Card(_look.CourseFill(lesson.Hue).Color, _look.Wash(lesson.Hue), new Thickness(15), body);
    }

    private Border Summary(PanelSummary summary)
    {
        string tone = summary.HasFiles ? "New" : "Ok";
        var icon = Look.Dot(34, _look.Brush($"{tone}Background"),
            summary.HasFiles ? Look.Icon("\uE8A5", 14, _look.Brush("NewInk")) : Look.Check(12, _look.Brush("OkInk")));
        var texts = new StackPanel { Children = { _look.Text(summary.Title, "Heading"), _look.Text(summary.Subtitle, "Caption", "Secondary") } };
        ToolTipService.SetToolTip(texts, summary.Subtitle);
        Button? show = null;
        if (summary.HasFiles)
        {
            show = _look.Raised(_look.Text(_text("show_fe2dfe"), "Body"), _text("show_fe2dfe"), "tray.next.show", () => _session.Perform(new(PanelCommand.OpenNews)));
            (show.MinHeight, show.Padding) = (32, new Thickness(14, 0, 14, 0));
        }
        var card = Card(_look.Brush(tone).Color, _look.Brush("Fill"), new Thickness(11, 8, 11, 8), Look.Row(12, icon, texts, show));
        card.MinHeight = 60;
        return card;
    }

    private Grid CoursesHeader(string detail, bool grid)
    {
        var views = Look.Line(2, View("\uE700", "list_ead496", "tray.layout.list", false), View("\uF0E2", "grid_a1b9db", "tray.layout.grid", true));
        var track = new Border { Background = _look.Brush("Fill2"), CornerRadius = Look.SmallRadius, Padding = new Thickness(3), Child = views, Margin = new Thickness(0, 0, 4, 0) };
        AutomationProperties.SetName(track, _text("course_view_5c2bda"));
        Name(track, "tray.viewToggle");
        var title = _look.Text(_text("your_courses_29b1b1"), "BodyStrong");
        title.Margin = new Thickness(4, 0, 0, 0);
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level2);
        return Look.Row(8, null, Look.Row(6, null, title, _look.Text(detail, "Caption", "Secondary")), track);

        ToggleButton View(string glyph, string name, string id, bool isGrid)
        {
            bool selected = grid == isGrid;
            var button = new ToggleButton
            {
                Content = Look.Icon(glyph, 12, _look.Brush(selected ? "Label" : "Secondary")), IsChecked = selected, Width = 32, Height = 24,
                Padding = new Thickness(0), BorderThickness = new Thickness(_look.IsContrast ? 1 : 0), CornerRadius = Look.SmallRadius, Background = selected ? _look.Brush("ControlHover") : new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            };
            // The boards mark the selection with a light surface; the WinUI default fills it with the accent.
            foreach (string state in new[] { "", "PointerOver", "Pressed" }) button.Resources[$"ToggleButtonBackgroundChecked{state}"] = _look.Brush("ControlHover");
            button.Click += (_, _) =>
            {
                button.IsChecked = selected; // one of the two is always on; the new state comes with the next drawing
                _session.SetGrid(isGrid);
            };
            AutomationProperties.SetName(button, _text(name));
            Name(button, id);
            ToolTipService.SetToolTip(button, _text(name));
            return button;
        }
    }

    private void Courses(PanelContent content)
    {
        var (courses, grid) = (content.Model.Courses, content.Look.Grid);
        _courses.Spacing = grid ? 8 : 2;
        if (courses.Count == 0) _courses.Children.Add(_look.Text(_text("no_synced_courses_049ad5"), "Caption", "Secondary"));
        for (int i = 0; i < courses.Count; i += grid ? 2 : 1)
        {
            if (!grid)
            {
                bool open = courses[i].Id == content.Expanded && content.Detail is not null;
                var row = CourseRow(courses[i], i, open, content.Look.Progress);
                if (!open) { _courses.Children.Add(row); continue; }
                // The row keeps its place: the border of the open course is drawn around it, not beside it.
                var region = Region(courses[i].Hue, new StackPanel { Margin = new Thickness(-1), Children = { row, Detail(content.Detail!, i, courses[i].Hue, new Thickness(8, 2, 8, 9)) } });
                Name(region, $"tray.course[{i}]");
                _courses.Children.Add(region);
                continue;
            }
            var pair = new Grid { ColumnSpacing = 8, ColumnDefinitions = { new ColumnDefinition(), new ColumnDefinition() } };
            _courses.Children.Add(pair);
            for (int slot = 0; slot < 2 && i + slot < courses.Count; slot++)
            {
                bool open = courses[i + slot].Id == content.Expanded && content.Detail is not null;
                var tile = CourseTile(courses[i + slot], i + slot, open, content.Look.Progress);
                Grid.SetColumn(tile, slot);
                pair.Children.Add(tile);
                if (open) _courses.Children.Add(Region(courses[i + slot].Hue, new Border { Margin = new Thickness(-1), Child = Detail(content.Detail!, i + slot, courses[i + slot].Hue, new Thickness(10, 13, 10, 10)) }));
            }
        }

        Border Region(long hue, UIElement child) => new()
        {
            Child = child, Background = _look.Wash(hue), BorderBrush = _look.Brush("Hairline"), BorderThickness = new Thickness(1), CornerRadius = Look.Radius,
        };
    }

    private Button CourseRow(PanelCourse course, int index, bool open, PanelProgress progress)
    {
        Border? fresh = course.New is null ? null : new Border
        {
            Background = _look.Brush("NewBackground"), CornerRadius = Look.SmallRadius, Padding = new Thickness(5, 1, 6, 1),
            Child = Look.Line(4, Look.Dot(5, _look.Brush("New")), _look.Text(course.New, "CaptionStrong", _look.NewInk)),
        };
        // Columns, not a line: when the room ends the name is cut and the badge stays.
        var name = new Grid { ColumnSpacing = 6, ColumnDefinitions = { new ColumnDefinition { Width = GridLength.Auto }, new ColumnDefinition { Width = GridLength.Auto } } };
        var title = _look.Text(course.Title, "BodyStrong");
        name.Children.Add(title);
        if (fresh is not null) { Grid.SetColumn(fresh, 1); name.Children.Add(fresh); }
        var status = course.Status is { } state ? Look.Line(5, Look.Dot(6, _look.Brush(Tone(state))), Medium(_look.Text(course.StatusText, "Caption", "Secondary"))) : null;
        var texts = new StackPanel { Children = { name, Look.Line(7, _look.Text(course.Meta, "Caption", "Secondary"), status) } };
        var graph = Progress(course, progress, tile: false);
        var row = Look.Row(12, CourseArtwork.Tile(_look, course.Id, course.ShortName, course.Hue, 38, 8, isPale: true), texts, Look.Line(13, graph, Look.Icon(open ? "\uE70D" : "\uE76C", 10, _look.Brush("Secondary"))));
        row.SizeChanged += (_, e) =>
        {
            title.MaxWidth = Math.Max(40, texts.ActualWidth - (fresh is null ? 0 : fresh.ActualWidth + 6));
            if (graph is not null) graph.Visibility = e.NewSize.Width >= 300 ? Visibility.Visible : Visibility.Collapsed;
        };
        var button = _look.Plain(row, Label(course, open), open ? $"tray.course[{index}].heading" : $"tray.course[{index}]", () => _session.Toggle(course));
        (button.MinHeight, button.Padding, button.CornerRadius) = (56, new Thickness(8, 0, 13, 0), Look.Radius);
        return Stretch(button);
    }

    private Button CourseTile(PanelCourse course, int index, bool open, PanelProgress progress)
    {
        var art = new Grid { Children = { CourseArtwork.Tile(_look, course.Id, course.ShortName, course.Hue, 28, 8, isPale: true) } };
        if (course.Updates > 0) art.Children.Add(_look.CountBadge(course.Updates));
        var meta = Look.Row(5, course.Status is { } state ? Look.Dot(6, _look.Brush(Tone(state))) : null, _look.Text(course.Meta, "Caption", "Secondary"), null);
        var tile = new StackPanel { Spacing = 7, Children = { Look.Row(8, art, _look.Text(course.Title, "BodyStrong"), null), meta } };
        if (Progress(course, progress, tile: true) is { } graph) tile.Children.Add(graph);
        var button = Look.Filled(tile, Label(course, open), $"tray.course[{index}]", _look.Wash(course.Hue), () => _session.Toggle(course), _look.Wash(course.Hue, "Fill2"), _look.Wash(course.Hue, "SelectionStrong"));
        (button.MinHeight, button.Padding, button.CornerRadius, button.VerticalContentAlignment) = (92, new Thickness(9), Look.Radius, VerticalAlignment.Top);
        (button.BorderThickness, button.BorderBrush) = (new Thickness(1), open ? _look.IsContrast ? _look.Brush("Accent") : new SolidColorBrush(_look.Course(course.Hue).Color) { Opacity = .65 } : _look.Brush("Hairline"));
        if (!_look.IsContrast) button.Resources["ButtonBorderBrushPointerOver"] = button.Resources["ButtonBorderBrushPressed"] = button.BorderBrush;
        return Stretch(button);
    }

    private FrameworkElement? Progress(PanelCourse course, PanelProgress style, bool tile)
    {
        if (course.Histogram.Length == 0 || style == PanelProgress.Hidden) return null;
        FrameworkElement graph = style == PanelProgress.Histogram
            ? _look.Histogram([.. course.Histogram.Select(bar => (bar.Watched, bar.IsNew))], _look.Course(course.Hue), tile ? 14 : 18, 1)
            : Look.Line(6, _look.Text($"{course.Done}/{course.Total}", "Caption", "Secondary"), _look.Pie((double)course.Done / Math.Max(1, course.Total), _look.Course(course.Hue), 18));
        if (style == PanelProgress.Histogram && !tile) graph.Width = 64;
        return graph;
    }

    private StackPanel Detail(PanelDetail detail, int index, long hue, Thickness padding)
    {
        var body = new StackPanel { Spacing = 8, Padding = padding };
        if (detail.Status.Length > 0)
        {
            var status = _look.Text(detail.Status, "Caption", "Secondary");
            status.Margin = new Thickness(2, 0, 0, 0);
            body.Children.Add(status);
        }
        var mark = detail.Mark is { } link ? Mark(link, $"tray.course.attendance[{index}]", "Body", 32) : null;
        if (detail.Note is { } note) body.Children.Add(Look.Row(6, null, Wrapped(note), mark));
        else if (detail.Main is { } main)
        {
            bool files = main.Action.Command == PanelCommand.OpenCourseFiles;
            var circle = Look.Dot(27, files ? _look.Brush("NewBackground") : _look.CourseFill(hue),
                Look.Icon(files ? "\uE8A5" : detail.NeedsSignIn ? "\uE77B" : "\uF5B0", files || detail.NeedsSignIn ? 11 : 8, files ? _look.Brush("NewInk") : _look.OnFill));
            var amount = detail.Amount.Length > 0 ? _look.Text(detail.Amount, "Caption", "Secondary") : null;
            var play = _look.Raised(Look.Row(8, circle, _look.Text(main.Text, "Body"), amount), main.Label, $"tray.course.play[{index}]", () => _session.Perform(main.Action));
            (play.MinHeight, play.Padding) = (31, new Thickness(3, 0, 10, 0));
            ToolTipService.SetToolTip(play, main.Label);
            body.Children.Add(Look.Row(6, null, Stretch(play), mark));
        }
        var links = new Grid { ColumnSpacing = 6 };
        if (detail.Files is { } newFiles)
        {
            links.ColumnDefinitions.Add(new ColumnDefinition());
            var show = Look.Filled(Look.Line(6, Look.Icon("\uE8A5", 12, _look.Brush("NewInk")), _look.Text(newFiles.Text, "Body", "NewInk")),
                newFiles.Label, $"tray.course.newFiles[{index}]", _look.Brush("NewBackground"), () => _session.Perform(newFiles.Action));
            (show.MinHeight, show.HorizontalAlignment) = (32, HorizontalAlignment.Stretch);
            links.Children.Add(show);
        }
        var page = _look.Raised(Look.Line(8, _look.Text(detail.Open.Text, "Body"), Look.Icon("\uE76C", 8, _look.Brush("Secondary"))),
            detail.Open.Label, $"tray.course.open[{index}]", () => _session.Perform(detail.Open.Action));
        (page.MinHeight, page.HorizontalAlignment) = (32, HorizontalAlignment.Stretch);
        Grid.SetColumn(page, links.ColumnDefinitions.Count);
        links.ColumnDefinitions.Add(new ColumnDefinition());
        links.Children.Add(page);
        body.Children.Add(links);
        return body;

        TextBlock Wrapped(string text)
        {
            var block = _look.Text(text, "Caption", "Secondary");
            block.TextWrapping = TextWrapping.Wrap;
            return block;
        }
    }

    private Grid Footer(bool canOpenFolder)
    {
        var icon = new Image { Width = 24, Height = 24, Source = new BitmapImage(new Uri("ms-appx:///Assets/AppIcon/BeepBar.ico")) };
        var open = _look.Plain(Look.Line(8, icon, _look.Text(_text("open_beepbar_769d77"), "BodyStrong")), _text("open_beepbar_769d77"), "tray.open", () => _session.Perform(new(PanelCommand.OpenApp)));
        (open.MinHeight, open.MinWidth, open.Padding) = (40, 141, new Thickness(6, 0, 8, 0));
        open.HorizontalContentAlignment = HorizontalAlignment.Left;
        var folder = Command(0, "\uE8B7", "open_the_courses_folder_6fe6b3", PanelCommand.OpenFolder);
        Look.Enable(folder, canOpenFolder);
        return Look.Row(8, null, new Border { Child = open, HorizontalAlignment = HorizontalAlignment.Left },
            Look.Line(4, folder, Command(1, "\uE713", "settings_456822", PanelCommand.OpenSettings), Command(2, "\uE7E8", "quit_beepbar_337fc3", PanelCommand.Quit)));

        Button Command(int index, string glyph, string name, PanelCommand command) =>
            _look.IconButton(glyph, _text(name), $"tray.tile[{index}]", 40, () => _session.Perform(new(command)));
    }

    // ----- Parts -----


    /// <summary>A card with a glow of its colour in the top right corner (.pnext in win.css).</summary>
    private Border Card(Windows.UI.Color tint, Brush ground, Thickness padding, UIElement child)
    {
        var glow = new RadialGradientBrush { Center = new(1, 0), GradientOrigin = new(1, 0), RadiusX = 1.2, RadiusY = 1.4 };
        glow.GradientStops.Add(new GradientStop { Offset = 0, Color = Look.Fade(tint, .30) });
        glow.GradientStops.Add(new GradientStop { Offset = .64, Color = Look.Fade(tint, 0) });
        var card = new Border
        {
            Background = ground, CornerRadius = Look.Radius,
            Child = new Border
            {
                Background = _look.IsContrast ? null : glow, BorderBrush = _look.TintEdge(tint, .28), BorderThickness = new Thickness(1), BackgroundSizing = BackgroundSizing.OuterBorderEdge,
                CornerRadius = Look.Radius, Padding = padding, Child = child,
            },
        };
        Look.Lift(card);
        return card;
    }

    /// <summary>«Fatta», «In aula» or «Annulla».</summary>
    private Button Mark(PanelLink link, string id, string style, double height)
    {
        bool undo = link.Action.Command == PanelCommand.Undo;
        var button = Look.Filled(Look.Line(8, undo ? Look.Icon("\uE7A7", 12, _look.OkInk) : Look.Check(11, _look.OkInk), Medium(_look.Text(link.Text, style, _look.OkInk))),
            link.Label, id, _look.Brush("OkBackground"), () => _session.Perform(link.Action));
        (button.MinHeight, button.Padding) = (height, new Thickness(11, 0, 11, 0));
        ToolTipService.SetToolTip(button, link.Label);
        return button;
    }

    private string Label(PanelCourse course, bool open)
    {
        string label = course.OpensPage ? string.Format(_text("open_in_beepbar_8b2b6f"), course.ShortName)
            : string.Format(_text(open ? "close_976731" : "show_actions_6e4014"), course.ShortName, course.Meta);
        return string.Join(", ", new[] { label, course.StatusText, course.ProgressLabel }.Where(part => part.Length > 0));
    }

    internal static string Tone(BeepBar.Core.Interop.Contract.HomeCardsItemStatus status) => status switch
    {
        BeepBar.Core.Interop.Contract.HomeCardsItemStatus.Behind => "Bad",
        BeepBar.Core.Interop.Contract.HomeCardsItemStatus.ABitBehind => "Warn",
        _ => "Ok",
    };

    /// <summary>One weight up from regular; what is already bolder stays.</summary>
    private static TextBlock Medium(TextBlock text)
    {
        if (text.FontWeight.Weight < 500) text.FontWeight = Microsoft.UI.Text.FontWeights.Medium;
        return text;
    }

    private static Button Stretch(Button button)
    {
        button.HorizontalAlignment = button.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        return button;
    }

    private static void Name(DependencyObject element, string id) => AutomationProperties.SetAutomationId(element, id);

    // ----- Focus -----

    /// <summary>A section that is made again takes the focus with it: it goes back to the same control.</summary>
    private (string Id, FocusState State)? FocusedId() =>
        _root.XamlRoot is { } xaml && FocusManager.GetFocusedElement(xaml) is Control control && AutomationProperties.GetAutomationId(control) is { Length: > 0 } id
            ? (id, control.FocusState) : null;

    private void Focus(string id, FocusState state)
    {
        if (state == FocusState.Unfocused || FocusedId()?.Id == id) return;
        _root.UpdateLayout();
        // Opening a course moves its id to the frame around the row, and Sync and Stop take turns.
        string[] names = id switch
        {
            "tray.sync" or "tray.stop" => ["tray.sync", "tray.stop"],
            _ when id.EndsWith(".heading", StringComparison.Ordinal) => [id, id[..^8]],
            _ => [id, id + ".heading"],
        };
        (Find(_root) ?? Find(_root, "tray.open"))?.Focus(state);

        Control? Find(DependencyObject parent, string? only = null)
        {
            for (int i = 0; i < VisualTreeHelper.GetChildrenCount(parent); i++)
            {
                var child = VisualTreeHelper.GetChild(parent, i);
                if (child is Control { IsEnabled: true } control && AutomationProperties.GetAutomationId(control) is var found && (only is null ? names.Contains(found) : found == only)) return control;
                if (Find(child, only) is { } inside) return inside;
            }
            return null;
        }
    }
}
