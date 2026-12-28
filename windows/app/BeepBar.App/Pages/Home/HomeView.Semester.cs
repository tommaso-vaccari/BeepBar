using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;

namespace BeepBar.App;

/// <summary>«Il semestre»: a column per week with a box per lesson, as tall as the lesson is long.</summary>
internal sealed partial class HomeView
{
    private const double ShortestChart = 190, Hours = 30, WeekGap = 3;

    /// <summary>There may be two hundred boxes: the button of WinUI has many more parts than one needs.</summary>
    private static readonly ControlTemplate BoxTemplate = (ControlTemplate)XamlReader.Load(
        "<ControlTemplate xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' TargetType='Button'><ContentPresenter Background='{TemplateBinding Background}' CornerRadius='{TemplateBinding CornerRadius}' HorizontalContentAlignment='Stretch' VerticalContentAlignment='Stretch'/></ControlTemplate>");

    private Grid Semester(HomePage page, HomeSemesterPlan plan)
    {
        var chart = Chart(page, plan);
        FrameworkElement key = _look.Text(_text("recordings_are_off_you_only_see_the_rhythm_of_th_2d5083"), "Caption", "Secondary");
        if (page.ShowsLessons)
        {
            var ink = _look.Brush("Secondary");
            var coming = Dashed(ink, .7, 1.5, 3);
            (coming.Width, coming.Height) = (12, 12);
            key = Look.Line(14, Key("watched_22d515", Square(new SolidColorBrush(ink.Color) { Opacity = .32 })), Key("to_watch_9ecf63", Square(ink)), Key("coming_a480bf", coming));
        }
        else ((TextBlock)key).TextWrapping = TextWrapping.Wrap;
        var chips = new Flow { Spacing = 6 };
        for (int i = 0; i < page.Cards.Count; i++) chips.Children.Add(Chip(page.Cards[i], $"home.semester.course[{i}]", State(page.Cards[i])));

        var semester = new Grid
        {
            RowSpacing = 12, Padding = new Thickness(Look.PaneInset, 6, Look.PaneInset, Look.PaneInset), RowDefinitions = { new(), new() { Height = GridLength.Auto }, new() { Height = GridLength.Auto } }, Children = { chart, key, chips },
        };
        Grid.SetRow(key, 1);
        Grid.SetRow(chips, 2);
        _fit = (_, height) => semester.MinHeight = height;
        return semester;

        StackPanel Key(string text, FrameworkElement swatch) => Look.Line(5, swatch, _look.Text(_text(text), "Caption", "Secondary"));
        static Border Square(Brush fill) => new() { Width = 12, Height = 12, CornerRadius = Look.SmallRadius, Background = fill };

        FrameworkElement? State(HomeCard card) =>
            !page.ShowsLessons ? card.Files.Length > 0 ? _look.Text(card.Files, "Caption", "Secondary") : null
            : card.PendingNote is not null || card.StatusText is null ? _look.Text(card.Left.Length > 0 ? card.Left : card.Meta, "Caption", "Secondary")
            : card.IsDone ? Look.Check(9, _look.Brush("Ok"))
            : Look.Line(5, Look.Dot(7, _look.Brush(TrayPanel.Tone(card.Status))), _look.Text(card.Left, "Caption", "Secondary"));
    }

    private Canvas Chart(HomePage page, HomeSemesterPlan plan)
    {
        var chart = new Canvas { MinHeight = ShortestChart * _scale, TabFocusNavigation = KeyboardNavigationMode.Once, XYFocusKeyboardNavigation = XYFocusKeyboardNavigationMode.Enabled };
        AutomationProperties.SetAutomationId(chart, "home.semester.chart");
        double left = Hours * _scale, axis = 20 * _scale;

        var now = new Border { Background = _look.Brush("Selection"), CornerRadius = Look.SmallRadius };
        if (_look.IsContrast) (now.BorderBrush, now.BorderThickness) = (_look.Brush("Accent"), new Thickness(1)); // its ground is the page's there
        chart.Children.Add(now);
        var lines = plan.Lines.Select(hours =>
        {
            var line = new Line { Stroke = _look.Brush("Hairline"), StrokeThickness = 1, StrokeDashArray = [3, 3], X1 = left };
            var label = _look.Text($"{hours} h", "Caption", "Tertiary");
            chart.Children.Add(line);
            chart.Children.Add(label);
            return (Line: line, Label: label, Share: (double)hours / plan.MaxHours);
        }).ToArray();
        var months = plan.Months.Select(month =>
        {
            var label = _look.Text(month.Name, "Caption", "Secondary");
            chart.Children.Add(label);
            return (Label: label, month.Week);
        }).ToArray();
        var boxes = new List<(Button View, int Week, double Under, double Share)>();
        for (int week = 0; week < plan.Weeks.Count; week++)
        {
            double under = 0;
            foreach (var box in plan.Weeks[week].Boxes)
            {
                var view = Box(box, boxes.Count);
                chart.Children.Add(view);
                boxes.Add((view, week, under, box.Share));
                under += box.Share;
            }
        }

        chart.SizeChanged += (_, e) =>
        {
            double width = Math.Max(0, e.NewSize.Width - left), height = Math.Max(0, e.NewSize.Height - axis), step = (width + WeekGap) / plan.Weeks.Count;
            foreach (var (line, label, share) in lines)
            {
                line.X2 = e.NewSize.Width;
                line.Y1 = line.Y2 = height * (1 - share);
                Canvas.SetTop(label, line.Y1 - 8 * _scale);
            }
            double free = double.PositiveInfinity;
            foreach (var (label, week) in months.Reverse())
            {
                double start = left + step * week;
                Canvas.SetLeft(label, start);
                Canvas.SetTop(label, height + 4);
                bool fits = start + label.DesiredSize.Width + 4 <= free; // with larger text a month of one week would run into the next
                label.Opacity = fits ? 1 : 0;
                if (fits) free = start;
            }
            (now.Width, now.Height) = (Math.Max(0, step - WeekGap), height);
            Canvas.SetLeft(now, left + step * (plan.Weeks.Count - 1));
            foreach (var (view, week, under, share) in boxes)
            {
                (view.Width, view.Height) = (Math.Max(1, step - WeekGap), Math.Max(3, height * share - 2));
                Canvas.SetLeft(view, left + step * week);
                Canvas.SetTop(view, height * (1 - under - share) + 1);
            }
        };
        return chart;
    }

    private Button Box(HomeBox box, int index)
    {
        var color = _look.Course(box.Hue);
        var faint = color.Color with { A = 77 };
        var button = new Button
        {
            Template = BoxTemplate, CornerRadius = Look.SmallRadius, UseSystemFocusVisuals = true, MinWidth = 0, MinHeight = 0,
            Background = box.Kind switch
            {
                HomeBoxKind.Done => new SolidColorBrush(faint),
                HomeBoxKind.ToDo => color,
                HomeBoxKind.Part => Look.Gradient(new(0, 0), new(0, 1), (0, color.Color), (1 - box.Watched, color.Color), (1 - box.Watched, faint), (1, faint)),
                HomeBoxKind.Plain => _look.IsContrast ? color : _look.Brush("Fill2"),
                _ => new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            },
        };
        if (box.Kind is HomeBoxKind.Wait or HomeBoxKind.Future) button.Content = Dashed(color, box.Kind == HomeBoxKind.Wait ? .7 : .45, 1.5, Look.SmallRadius.TopLeft);
        else if (box.IsNew)
        {
            var dot = Look.Dot(7, _look.IsContrast ? _look.OnFill : _look.Brush("New"));
            (dot.HorizontalAlignment, dot.VerticalAlignment, dot.Margin) = (HorizontalAlignment.Right, VerticalAlignment.Top, new Thickness(0, 3, 3, 0));
            button.Content = dot;
        }
        AutomationProperties.SetName(button, box.Label);
        AutomationProperties.SetAutomationId(button, $"home.semester.box[{index}]");
        ToolTipService.SetToolTip(button, box.Label);
        button.Tag = box.LessonId is { } id ? $"box {id}" : $"day {box.CourseId} {index}"; // not «lesson»: the same one may be in the list too
        button.PointerEntered += (_, _) => button.Opacity = .8;
        button.PointerExited += (_, _) => button.Opacity = 1;
        button.Click += (_, _) => { if (box.LessonId is { } lesson) _session.Play(lesson, box.CourseId); else _session.OpenCourse(box.CourseId); };
        return button;
    }

    /// <summary>A course with its colour, on a line that wraps.</summary>
    private Button Chip(HomeCard card, string id, FrameworkElement? state)
    {
        var chip = Look.Filled(Look.Line(6, new Border { Width = 18, Height = 18, CornerRadius = Look.SmallRadius, Background = _look.Course(card.Hue) }, _look.Text(card.ShortName, "CaptionStrong"), state),
            Said(card.Name, card.Meta, card.StatusText, card.PendingNote), id, _look.Brush("Fill2"), () => _session.OpenCourse(card.Id), _look.Brush("SelectionStrong"), _look.Brush("RowSelected"));
        (chip.MinHeight, chip.Padding, chip.CornerRadius, chip.Tag) = (30, new Thickness(6, 0, 10, 0), Look.Radius, $"chip {card.Id}");
        AutomationProperties.SetHelpText(chip, _text("open_the_course_in_beepbar_37023a"));
        return chip;
    }

    /// <summary>From left to right, on as many lines as it takes.</summary>
    private sealed partial class Flow : Panel
    {
        public double Spacing { get; init; }

        protected override Size MeasureOverride(Size available)
        {
            foreach (var child in Children) child.Measure(new(available.Width, double.PositiveInfinity));
            return Walk(available.Width, null);
        }

        protected override Size ArrangeOverride(Size final)
        {
            Walk(final.Width, (child, place) => child.Arrange(place));
            return final;
        }

        private Size Walk(double width, Action<UIElement, Rect>? put)
        {
            double x = 0, y = 0, widest = 0;
            for (int first = 0; first < Children.Count;)
            {
                int end = first;
                double tallest = 0;
                for (x = 0; end < Children.Count && (end == first || x + Children[end].DesiredSize.Width <= width); end++)
                {
                    x += Children[end].DesiredSize.Width + Spacing;
                    tallest = Math.Max(tallest, Children[end].DesiredSize.Height);
                }
                widest = Math.Max(widest, x - Spacing);
                x = 0;
                for (; first < end; x += Children[first++].DesiredSize.Width + Spacing) put?.Invoke(Children[first], new(x, y, Children[first].DesiredSize.Width, tallest));
                y += tallest + Spacing;
            }
            return new(Math.Min(widest, width), Math.Max(0, y - Spacing));
        }
    }
}
