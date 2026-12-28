using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

/// <summary>The course pane of Home: what the layouts share, and the column with one card per course.</summary>
internal sealed partial class HomeView
{
    /// <summary>Gives the content its size from the width and the height of the pane, which is 0 where the page scrolls as a whole.</summary>
    private Action<double, double>? _fit;

    private void DrawCourses(HomePage page)
    {
        _fit = null;
        _courses.Scroll.Content = page switch
        {
            { CoursesEmpty: { } empty } => new StackPanel { Padding = new Thickness(9, 0, 9, 9), Children = { Note(empty) } },
            { Week: { } week } => Week(week),
            { Mosaic: { } mosaic } => Mosaic(page, mosaic),
            { Semester: { } semester } => Semester(page, semester),
            _ => Column(page),
        };
        _courses.Bottom.Child = page.Go is { } go && page.Mosaic is null ? StartHere(go) : null;
    }

    private void FitCourses()
    {
        if (_courses.Scroll.ActualWidth > 0) _fit?.Invoke(_courses.Scroll.ActualWidth, double.IsNaN(_page.Height) ? 0 : _courses.Scroll.ActualHeight);
    }

    private StackPanel Column(HomePage page)
    {
        const double space = 12;
        var list = new StackPanel { Spacing = space, Padding = new Thickness(Look.PaneInset, 0, Look.PaneInset, Look.PaneInset) };
        for (int i = 0; i < page.Cards.Count; i++) list.Children.Add(Card(page.Cards[i], i));
        // The cards share the height of the pane, as far as they stay readable; past that the pane scrolls.
        int count = page.Cards.Count;
        _fit = (_, height) =>
        {
            foreach (FrameworkElement card in list.Children) card.Height = Math.Clamp((height - Look.PaneInset - space * (count - 1)) / count, 143 * _scale, 176 * _scale);
        };
        return list;
    }

    /// <summary>The whole card opens the course; what does something else lies on top of it. The other parts let the click through.</summary>
    private Grid Card(HomeCard card, int index)
    {
        var view = new Grid { Children = { Open(card, index), ColumnContent(card, index) } };
        AutomationProperties.SetAutomationId(view, $"home.course[{index}]");
        return view;
    }

    private Button Open(HomeCard card, int index)
    {
        var open = Tinted(card.Hue, Said(card.Name, card.Meta, card.New, card.StatusText, card.ProgressLabel, card.Files, card.PendingNote, card.LastFile), $"home.course.open[{index}]", () => _session.OpenCourse(card.Id));
        AutomationProperties.SetHelpText(open, _text("open_the_course_in_beepbar_37023a"));
        open.Tag = $"open {card.Id}";
        return open;
    }

    private Button Tinted(long hue, string name, string id, Action click)
    {
        var button = Stretch(Look.Filled("", name, id, _look.Tint(hue, .17), click, _look.Tint(hue, .17, isOver: true), _look.Tint(hue, .24, isOver: true)));
        (button.VerticalAlignment, button.CornerRadius, button.BorderThickness) = (VerticalAlignment.Stretch, Look.Radius, new Thickness(1));
        button.BackgroundSizing = BackgroundSizing.OuterBorderEdge;
        button.BorderBrush = _look.TintEdge(hue);
        if (_look.IsContrast) return button; // under the pointer it is the edge of Look.Filled
        button.Resources["ButtonBorderBrushPointerOver"] = button.Resources["ButtonBorderBrushPressed"] = _look.TintEdge(hue, .38);
        Look.Lift(button);
        return button;
    }

    private Grid ColumnContent(HomeCard card, int index)
    {
        var header = Look.Row(12, CourseArtwork.Tile(_look, card.Id, card.ShortName, card.Hue, 44, 10, showLabel: true),
            new StackPanel { VerticalAlignment = VerticalAlignment.Center, Children = { _look.Text(card.Title, "BodyStrongLarge"), _look.Text(card.Meta, "Caption", "Secondary") } },
            Look.Line(12, New(card), Chevron()));
        var state = Look.Line(8, Status(card), Files(card));
        FrameworkElement middle = card.Histogram.Count > 0 ? Look.Row(10, null, _look.Histogram(card.Histogram, _look.Course(card.Hue), 18, 2, widest: 10, outlined: true), state)
            : Look.Row(10, null, _look.Text(card.PendingNote ?? card.LastFile ?? "", "Caption", "Secondary"), state);
        // A narrow card keeps its lessons and gives up the words, which the card says to a screen reader anyway.
        middle.SizeChanged += (_, e) => state.Visibility = e.NewSize.Width < 250 ? Visibility.Collapsed : Visibility.Visible;
        return Rows(card, index, header, middle, new Thickness(12, 12, 12, 11), 34);
    }

    /// <summary>Two parts to look at and, at the bottom, what can be done.</summary>
    private Grid Rows(HomeCard card, int index, FrameworkElement top, FrameworkElement middle, Thickness padding, double height)
    {
        var grid = new Grid { Padding = padding, RowDefinitions = { new() { Height = GridLength.Auto }, new(), new() { Height = GridLength.Auto } }, Children = { top, middle, Actions(card, index, height) } };
        Grid.SetRow(middle, 1);
        Grid.SetRow((FrameworkElement)grid.Children[2], 2);
        middle.VerticalAlignment = VerticalAlignment.Center;
        top.IsHitTestVisible = middle.IsHitTestVisible = false;
        return grid;
    }

    // ----- Parts of a card -----

    private Border? New(HomeCard card) => card.New.Length == 0 ? null : new Border
    {
        Background = _look.Brush("NewBackground"), CornerRadius = Look.SmallRadius, Padding = new Thickness(6, 1, 7, 1), VerticalAlignment = VerticalAlignment.Center,
        Child = Look.Line(4, Look.Dot(6, _look.Brush("New")), _look.Text(card.New, "CaptionStrong", _look.NewInk)),
    };

    private StackPanel? Status(HomeCard card) =>
        card.StatusText is { } status ? Look.Line(6, Look.Dot(7, _look.Brush(TrayPanel.Tone(card.Status))), _look.Text(status, "CaptionStrong", "Secondary")) : null;

    private Border? Files(HomeCard card) => card.Files.Length == 0 ? null : new Border
    {
        Background = _look.Brush("Surface2"), BorderBrush = _look.Brush("Hairline"), BorderThickness = new Thickness(1), CornerRadius = Look.SmallRadius, Padding = new Thickness(7, 1, 7, 1),
        Child = Look.Line(4, Look.Icon("\uE7C3", 10, _look.Brush("Label")), _look.Text(card.Files, "CaptionStrong")),
    };

    private FrameworkElement Actions(HomeCard card, int index, double height)
    {
        if (card.Next is not { } next)
        {
            var summary = _look.Text(card.Summary ?? "", "CaptionStrong", card.IsDone ? _look.OkInk : _look.Brush("Secondary"));
            var line = Look.Row(6, card.IsDone ? Look.Check(11, _look.OkInk) : null, summary, null);
            (line.MinHeight, line.Margin, line.IsHitTestVisible) = (height, new Thickness(4, 0, 4, 0), false);
            return line;
        }
        Button? mark = null;
        if (card.MarkTarget is not null)
        {
            Func<PointerSpot?> pressed = null!;
            mark = Look.Filled(Look.Line(7, Look.Check(11, _look.OkInk), _look.Text(_text("in_class_ebe6a9"), "BodyStrong", _look.OkInk)), $"{card.MarkLabel}, {card.Name}", $"home.course.attendance[{index}]",
                _look.Brush("OkBackground"), () => _session.Mark(card, pressed()));
            pressed = PointerPresses.Of(mark);
            (mark.Tag, mark.Height, mark.Padding) = ($"mark {card.Id}", height * _scale, new Thickness(11, 0, 11, 0));
            ToolTipService.SetToolTip(mark, card.MarkLabel);
        }
        return Look.Row(6, null, Play(card, next, index, height), mark);
    }

    private Button Play(HomeCard card, HomeNext next, int index, double height)
    {
        var dot = Look.Dot(height - 6, _look.CourseFill(card.Hue), Look.Icon("\uF5B0", 9, _look.OnFill));
        var amount = next.Amount.Length > 0 ? _look.Text(next.Amount, "Caption", "Secondary") : null;
        var row = Look.Row(8, dot, _look.Text(next.Title, "BodyStrong"), amount);
        // The title goes on for a few letters more where there is no room for both.
        if (amount is not null) row.SizeChanged += (_, e) => amount.Visibility = e.NewSize.Width < 110 ? Visibility.Collapsed : Visibility.Visible;
        var button = Stretch(_look.Raised(row, $"{next.Label}, {card.Name}", $"home.course.play[{index}]", () => _session.Play(card), _look.IsDark ? null : _look.Brush("Surface2")));
        (button.Tag, button.Height, button.Padding) = ($"play {card.Id}", height * _scale, new Thickness(3, 0, 9, 0));
        ToolTipService.SetToolTip(button, next.Label);
        return button;
    }
}
