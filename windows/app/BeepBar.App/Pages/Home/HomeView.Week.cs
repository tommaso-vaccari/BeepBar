using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;

namespace BeepBar.App;

/// <summary>«Questa settimana»: the lessons on their days, those of last week and what is left from before. And «Parti da qui», which the semester has too.</summary>
internal sealed partial class HomeView
{
    private const double DaySpacing = 6, DayHeader = 22, DayPadding = 6, ShortestSlot = 68, TallestSlot = 128, LastSlot = 64;
    /// <summary>In a narrower day the number goes under the name.</summary>
    private const double RoomForHeader = 58;
    /// <summary>Below the first the line of a new lesson would be under its «Nuova», below the second its name too: a dot says it there.</summary>
    private const double RoomForNew = 104, RoomForPill = 82, RoomForLine = 78, RoomForTwoLines = 96;

    private Grid Week(HomeWeekPlan plan)
    {
        int index = 0;
        var slots = new List<(FrameworkElement View, TextBlock? Line, double Room, FrameworkElement? Pill, FrameworkElement? Dot)>();
        var headers = new List<StackPanel>();
        var current = Days(plan.Current, isLast: false);
        var title = Look.Line(8, _look.Text(_text("last_week_b988f9"), "CaptionStrong"), _look.Text(plan.Last.Range, "Caption", "Secondary"));
        AutomationProperties.SetHeadingLevel(title.Children[0], AutomationHeadingLevel.Level3);
        var before = new StackPanel { Spacing = 6, Children = { title, Days(plan.Last, isLast: true) } };
        if (plan.Older is { } older) before.Children.Add(Older(older));

        var weeks = new Grid { RowSpacing = 12, Padding = new Thickness(Look.PaneInset, 2, Look.PaneInset, Look.PaneInset), RowDefinitions = { new(), new() { Height = GridLength.Auto } }, Children = { current, before } };
        Grid.SetRow(before, 1);
        int most = plan.Current.Days.Max(day => day.Slots.Count);
        // This week takes the room that is left, with slots that stay readable; past that the pane scrolls.
        _fit = (width, height) =>
        {
            bool narrow = (width - weeks.Padding.Left - weeks.Padding.Right) / 5 - 9 < RoomForHeader * _scale; // the gap between two days and the padding of one
            foreach (var header in headers) (header.Orientation, header.Spacing) = narrow ? (Orientation.Vertical, 0) : (Orientation.Horizontal, 4);
            double free = height - before.ActualHeight - weeks.RowSpacing - weeks.Padding.Top - weeks.Padding.Bottom;
            double slot = Math.Clamp((free - 2 * DayPadding - DayHeader * (narrow ? 2 : 1) * _scale) / Math.Max(1, most) - DaySpacing, ShortestSlot * _scale, TallestSlot * _scale);
            current.MinHeight = Math.Max(0, free);
            foreach (var (view, line, room, pill, dot) in slots)
            {
                view.Height = slot;
                if (pill is not null && dot is not null) (pill.Visibility, dot.Visibility) = slot < RoomForPill * _scale ? (Visibility.Collapsed, Visibility.Visible) : (Visibility.Visible, Visibility.Collapsed);
                if (line is null) continue;
                line.Visibility = slot < room * _scale ? Visibility.Collapsed : Visibility.Visible;
                line.MaxLines = slot < RoomForTwoLines * _scale ? 1 : 2;
            }
        };
        before.SizeChanged += (_, _) => FitCourses();
        return weeks;

        Grid Days(HomeWeek week, bool isLast)
        {
            var days = new Grid { ColumnSpacing = isLast ? 2 : 3 };
            for (int i = 0; i < week.Days.Count; i++)
            {
                var day = week.Days[i];
                var number = _look.Text($"{day.Date.Day}", "BodyStrong", day.IsToday ? "OnAccent" : "Label");
                number.HorizontalAlignment = HorizontalAlignment.Center;
                var header = Look.Line(4, _look.Text(day.Name, "CaptionStrong", day.IsToday ? "Label" : "Secondary"),
                    new Border { Child = number, MinWidth = 24, Padding = new Thickness(3, 0, 3, 0), CornerRadius = Look.Radius, Background = day.IsToday ? _look.Brush("Accent") : null });
                (header.HorizontalAlignment, header.MinHeight) = (HorizontalAlignment.Center, DayHeader * _scale);
                headers.Add(header);
                var column = new StackPanel { Spacing = isLast ? 4 : DaySpacing, Children = { header } };
                foreach (var slot in day.Slots)
                {
                    var view = Slot(slot, index++, week.IsDense, isLast, out var line, out var pill, out var dot);
                    if (isLast) view.Height = LastSlot * _scale;
                    else slots.Add((view, line, slot.IsNew && !week.IsDense ? RoomForNew : RoomForLine, pill, dot));
                    column.Children.Add(view);
                }
                var box = new Border { Child = column, Padding = new Thickness(3, isLast ? 2 : DayPadding, 3, isLast ? 2 : DayPadding), CornerRadius = Look.Radius };
                if (day.IsToday) (box.Background, box.BorderBrush, box.BorderThickness) = (_look.Brush("Selection"), _look.Brush("Hairline"), new Thickness(1));
                days.ColumnDefinitions.Add(new ColumnDefinition());
                Grid.SetColumn(box, i);
                days.Children.Add(box);
            }
            return days;
        }
    }

    /// <summary>A course on a day. A click plays the lesson, or opens the course where there is none.</summary>
    private Grid Slot(HomeSlot slot, int index, bool isDense, bool isLast, out TextBlock? line, out FrameworkElement? pill, out FrameworkElement? dot)
    {
        bool bare = slot.Kind is HomeSlotKind.Wait or HomeSlotKind.Next or HomeSlotKind.Past, isToday = slot.Kind == HomeSlotKind.Today;
        double side = isLast ? 22 : 26, inset = isLast ? 6 : 7;
        var tile = CourseArtwork.Tile(_look, slot.CourseId, slot.ShortName, slot.Hue, side, 6);
        bool done = slot.Kind == HomeSlotKind.Done;
        // Only the cover fades: half transparent words could not be read.
        (tile.HorizontalAlignment, tile.Margin, tile.Opacity) = (HorizontalAlignment.Left, new Thickness(0, 0, 0, 2), done ? .5 : bare ? .7 : 1);
        var words = new StackPanel { Margin = new Thickness(inset), VerticalAlignment = VerticalAlignment.Top, Children = { tile, _look.Text(slot.ShortName, "CaptionStrong", done ? "Secondary" : "Label") } };
        (line, pill, dot) = (null, null, null);
        if (slot.Line.Length > 0 && !isLast) 
        {
            var text = _look.Text(slot.Line, isToday ? "CaptionStrong" : "Caption", isToday ? "Label" : "Secondary");
            if (!slot.IsNew) text.TextWrapping = TextWrapping.Wrap;
            words.Children.Add(line = text);
        }

        string fresh = _text("new_d7294b");
        var fill = bare ? new SolidColorBrush(Microsoft.UI.Colors.Transparent) : (Brush)_look.Tint(slot.Hue, .22);
        var open = Stretch(Look.Filled(words, Said(slot.Label, slot.IsNew ? fresh : null), $"home.week.slot[{index}]", fill,
            () => { if (slot.Lesson is { } lesson) _session.Play(lesson.Id, slot.CourseId); else _session.OpenCourse(slot.CourseId); },
            bare ? _look.Brush("RowHover") : _look.Tint(slot.Hue, .3), bare ? _look.Brush("RowSelected") : _look.Tint(slot.Hue, .38)));
        (open.VerticalAlignment, open.VerticalContentAlignment, open.CornerRadius) = (VerticalAlignment.Stretch, VerticalAlignment.Stretch, Look.Radius);
        open.Tag = slot.Lesson is { } played ? $"lesson {played.Id}" : $"day {slot.CourseId} {index}";
        AutomationProperties.SetHelpText(open, _text(slot.Lesson is null ? "open_the_course_in_beepbar_37023a" : "play_15ccab"));
        ToolTipService.SetToolTip(open, Said(slot.CourseName, slot.Lesson?.Title));
        if (!bare)
        {
            (open.BorderBrush, open.BorderThickness) = (_look.Brush(isToday ? "Accent" : "Hairline"), new Thickness(isToday ? 1.5 : 1));
            if (!_look.IsContrast) open.Resources["ButtonBorderBrushPointerOver"] = open.Resources["ButtonBorderBrushPressed"] = open.BorderBrush;
        }

        var view = new Grid { Children = { open } };
        if (bare) view.Children.Add(Dashed(_look.Brush("Secondary"), slot.Kind == HomeSlotKind.Wait ? .5 : .32, 1, Look.Radius.TopLeft));
        if (slot.Kind == HomeSlotKind.Part && !isLast)
        {
            var track = _look.Track(slot.Lesson!.Fraction, _look.Course(slot.Hue), 3);
            (track.VerticalAlignment, track.Margin, track.IsHitTestVisible) = (VerticalAlignment.Bottom, new Thickness(8, 0, 8, 6), false);
            view.Children.Add(track);
        }
        if (slot.IsNew)
        {
            dot = Look.Dot(7, _look.Brush("New"));
            (dot.HorizontalAlignment, dot.VerticalAlignment, dot.IsHitTestVisible, dot.Margin) = (HorizontalAlignment.Right, VerticalAlignment.Bottom, false, new Thickness(0, 0, inset + 2, inset + 6)); // over the track of a started one
            view.Children.Add(dot);
            if (!isLast && !isDense)
            {
                pill = _look.Pill(fresh, _look.Brush("New"), _look.OnNew);
                (pill.HorizontalAlignment, pill.VerticalAlignment, pill.IsHitTestVisible, pill.Margin) = (HorizontalAlignment.Left, VerticalAlignment.Bottom, false, new Thickness(inset, 0, 0, inset));
                view.Children.Add(pill);
            }
        }
        if (slot.Lesson is { CheckboxVisible: true } known)
        {
            var check = LessonCheck.Of(known.Title, known.IsDone, true, known.CheckboxEnabled, $"home.week.check[{index}]", _text, _ => _session.Toggle(known));
            check.Tag = $"check {known.Id}";
            (check.HorizontalAlignment, check.VerticalAlignment, check.Margin) = (HorizontalAlignment.Right, VerticalAlignment.Top, new Thickness(0, 0, -7, 0));
            view.Children.Add(check);
        }
        return view;
    }

    /// <summary>What is left from before last week, as wide as its hours.</summary>
    private StackPanel Older(HomeOlder older)
    {
        var bar = new Grid { ColumnSpacing = 3 };
        for (int i = 0; i < older.Parts.Count; i++)
        {
            var part = older.Parts[i];
            var color = _look.Course(part.Hue);
            var open = Stretch(Look.Filled(new Border { Height = 8, CornerRadius = Look.SmallRadius, Background = color }, Said(part.CourseName, $"~{Math.Round(part.Hours, MidpointRounding.AwayFromZero)} h"),
                $"home.week.older[{i}]", new SolidColorBrush(Microsoft.UI.Colors.Transparent), () => _session.OpenCourse(part.CourseId), _look.Brush("RowHover"), _look.Brush("RowSelected")));
            (open.Height, open.Tag) = (20, $"older {part.CourseId}"); // more than the bar, for the pointer
            ToolTipService.SetToolTip(open, AutomationProperties.GetName(open));
            bar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(Math.Max(part.Hours, .3), GridUnitType.Star), MinWidth = 6 });
            Grid.SetColumn(open, i);
            bar.Children.Add(open);
        }
        return new StackPanel { Margin = new Thickness(0, 6, 0, 0), Children = { Look.Row(8, null, _look.Text(older.Text, "CaptionStrong"), _look.Text(_text("you_ll_find_them_on_the_right_3429a2"), "Caption", "Secondary")), bar } };
    }

    // ----- «Parti da qui» -----

    private FrameworkElement StartHere(HomeGo go)
    {
        FrameworkElement cover = go.Kind switch
        {
            HomeGoKind.Play => CourseArtwork.Tile(_look, go.CourseId, go.ShortName, go.Hue, 44, 8),
            HomeGoKind.Files => Square("Fill2", Look.Icon("\uE7C3", 18, _look.Brush("Secondary"))),
            HomeGoKind.Pending => Square("Fill2", Look.Icon("\uE823", 18, _look.Brush("Secondary"))),
            _ => Square("OkBackground", Look.Check(18, _look.Brush("OkInk"))),
        };
        var words = new StackPanel { Children = { _look.Text(go.Eyebrow, "CaptionStrong", "Secondary") } };
        if (go.Title is { } title) words.Children.Add(_look.Text(title, "BodyStrong"));
        if (go.Why is { } why) words.Children.Add(_look.Text(why, "Caption", "Secondary"));
        var disc = go.Kind != HomeGoKind.Play ? null
            : go.NeedsSignIn ? Look.Dot(36, _look.Brush("Warn"), Look.Icon("\uE77B", 14, _look.OnWarn)) : Look.Dot(36, _look.Brush("Accent"), Look.Icon("\uF5B0", 14, _look.Brush("OnAccent")));
        var row = Look.Row(11, cover, words, go.Button is null ? null : Look.Line(8, _look.Text(go.Button, "CaptionStrong", go.Kind == HomeGoKind.Files ? "NewInk" : "Secondary"), disc));
        (row.MinHeight, row.Padding) = (62, new Thickness(8, 8, 9, 8));
        var margin = new Thickness(Look.PaneInset, 0, Look.PaneInset, Look.PaneInset);
        if (go.Button is null)
        {
            var calm = new Border { Child = row, Margin = margin, Background = _look.Brush("Fill"), BorderBrush = _look.Brush("Hairline"), BorderThickness = new Thickness(1), CornerRadius = Look.Radius };
            AutomationProperties.SetAutomationId(calm, "home.go");
            return calm;
        }
        string name = Said(go.Button, go.Eyebrow, go.Title, go.Why);
        var button = go.Kind == HomeGoKind.Play ? Tinted(go.Hue, name, "home.go", () => _session.Start(go))
            : Stretch(Look.Filled("", name, "home.go", _look.Brush("Fill"), () => _session.Start(go), _look.Brush("Fill2"), _look.Brush("SelectionStrong")));
        (button.Content, button.Margin, button.CornerRadius) = (row, margin, Look.Radius);
        return button;

        Border Square(string fill, FrameworkElement icon)
        {
            (icon.HorizontalAlignment, icon.VerticalAlignment) = (HorizontalAlignment.Center, VerticalAlignment.Center);
            return new Border { Width = 44, Height = 44, CornerRadius = Look.Radius, Background = _look.Brush(fill), Child = icon };
        }
    }

    /// <summary>The edge of something that is still to come.</summary>
    private static Rectangle Dashed(SolidColorBrush color, double opacity, double width, double radius) => new()
    {
        Stroke = new SolidColorBrush(color.Color) { Opacity = opacity }, StrokeThickness = width, StrokeDashArray = [3 / width, 2.5 / width], RadiusX = radius, RadiusY = radius, IsHitTestVisible = false,
    };
}
