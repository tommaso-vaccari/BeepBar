using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

/// <summary>«Arretrato»: a tile per course, as large as the hours that are left.</summary>
internal sealed partial class HomeView
{
    /// <summary>The box the plan is made in: in a lower one the tiles would have no room for the words their size promises.</summary>
    private const double ShortestMosaic = 420, TileGap = 3;

    private Grid Mosaic(HomePage page, HomeMosaicPlan plan)
    {
        var number = _look.Text(plan.Number, plan.AllCaughtUp ? "Title" : "Display", plan.AllCaughtUp ? "OkInk" : "Label");
        var unit = _look.Text(plan.Unit, "Subtitle", "Secondary");
        (unit.VerticalAlignment, unit.Margin) = (VerticalAlignment.Bottom, new Thickness(0, 0, 0, 3));
        var words = new StackPanel { Children = { _look.Text(plan.Caption, "BodyStrong"), _look.Text(plan.Detail, "Caption", "Secondary") } };
        var total = Look.Row(12, Look.Line(4, number, plan.Unit.Length > 0 ? unit : null), words, null);
        total.Margin = new Thickness(Look.PaneInset, 0, Look.PaneInset, 8);

        var cards = page.Cards.ToDictionary(card => card.Id);
        var area = new Canvas { MinHeight = ShortestMosaic * _scale, Margin = new Thickness(Look.PaneInset - TileGap, 0, Look.PaneInset - TileGap, 0) };
        for (int i = 0; i < plan.Tiles.Count; i++) area.Children.Add(Tile(plan.Tiles[i], cards[plan.Tiles[i].CourseId], i, plan.AllCaughtUp, page.ShowsLessons));
        // The plan is in shares of the area: another size only stretches it.
        area.SizeChanged += (_, e) =>
        {
            for (int i = 0; i < plan.Tiles.Count; i++)
            {
                var (frame, view) = (plan.Tiles[i].Frame, (FrameworkElement)area.Children[i]);
                (view.Width, view.Height) = (Math.Max(0, frame.Width * e.NewSize.Width - 2 * TileGap), Math.Max(0, frame.Height * e.NewSize.Height - 2 * TileGap));
                Canvas.SetLeft(view, frame.X * e.NewSize.Width + TileGap);
                Canvas.SetTop(view, frame.Y * e.NewSize.Height + TileGap);
            }
        };

        var footer = new StackPanel { Spacing = 8, Margin = new Thickness(Look.PaneInset, 10, Look.PaneInset, Look.PaneInset) };
        if (plan.CaughtUp.Count > 0)
        {
            var chips = new Flow { Spacing = 6, Children = { _look.Text(_text("caught_up_6d0c8c"), "CaptionStrong", "Secondary") } };
            for (int i = 0; i < plan.CaughtUp.Count; i++) chips.Children.Add(Chip(cards[plan.CaughtUp[i]], $"home.mosaic.done[{i}]", Look.Check(9, _look.Brush("Ok"))));
            footer.Children.Add(chips);
        }
        footer.Children.Add(Look.Row(4, _look.Text(plan.Today.Today, "CaptionStrong"), _look.Text(plan.Today.Next is { } next ? $"· {next}" : "", "Caption", "Secondary"), null));

        var mosaic = new Grid { RowDefinitions = { new() { Height = GridLength.Auto }, new(), new() { Height = GridLength.Auto } }, Children = { total, area, footer } };
        Grid.SetRow(area, 1);
        Grid.SetRow(footer, 2);
        _fit = (_, height) => mosaic.MinHeight = height;
        return mosaic;
    }

    private Grid Tile(HomeTile tile, HomeCard card, int index, bool allCaughtUp, bool hasLessons)
    {
        var size = tile.Size;
        bool large = size == HomeTileSize.ExtraLarge, small = size == HomeTileSize.Small;
        double inset = size <= HomeTileSize.Medium ? 9 : 11;
        var cover = new CoverPicture(_look, card.Id, card.ShortName, card.Hue);
        var picture = new Grid { CornerRadius = Look.Radius, Children = { cover, new Border { Background = CoverPicture.Shade() } } };
        var open = Look.Filled(picture, Said(card.Name, tile.IsHot ? _text("start_here_b20cae") : null, tile.Amount, hasLessons ? tile.Lessons.Length > 0 ? tile.Lessons : card.ToWatch : tile.Unit, card.StatusText ?? card.PendingNote, card.New), $"home.mosaic.tile[{index}]",
            _look.CourseFill(card.Hue), () => _session.OpenCourse(card.Id));
        (open.HorizontalAlignment, open.VerticalAlignment, open.CornerRadius) = (HorizontalAlignment.Stretch, VerticalAlignment.Stretch, Look.Radius);
        (open.HorizontalContentAlignment, open.VerticalContentAlignment, open.Tag) = (HorizontalAlignment.Stretch, VerticalAlignment.Stretch, $"open {card.Id}");
        AutomationProperties.SetHelpText(open, _text("open_the_course_in_beepbar_37023a"));

        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(inset), IsHitTestVisible = false };
        _look.Plate(words);
        if (tile.IsHot) words.Children.Add(White(_text("start_here_b20cae"), "CaptionStrong", .86));
        words.Children.Add(White(tile.Name, large ? "Heading" : size == HomeTileSize.Large ? "BodyStrong" : "CaptionStrong"));
        if (tile.Amount.Length > 0)
        {
            var amount = White(tile.Amount, size switch { HomeTileSize.ExtraLarge => "Display", HomeTileSize.Large => "Title", HomeTileSize.Medium => "DialogTitle", _ => "Subtitle" });
            var unit = White(tile.Unit, large ? "BodyStrong" : "CaptionStrong", .86);
            (unit.VerticalAlignment, unit.Margin) = (VerticalAlignment.Bottom, new Thickness(0, 0, 0, large ? 6 : 4));
            words.Children.Add(Look.Line(5, amount, unit));
        }
        if (hasLessons)
        {
            FrameworkElement sign = card.PendingNote is null ? Look.Dot(7, _look.IsContrast ? _look.OnFill : _look.Brush(TrayPanel.Tone(card.Status))) : Look.Icon("\uE823", 10, _look.OnFill);
            var status = new TextBlock { Style = White("", "CaptionStrong").Style, Foreground = _look.OnFill, Opacity = _look.IsContrast ? 1 : .94, TextTrimming = TextTrimming.CharacterEllipsis, Inlines = { new Run { Text = card.PendingNote ?? card.StatusText ?? card.Left } } };
            if (tile.Lessons.Length > 0) status.Inlines.Add(new Run { Text = $"   {tile.Lessons}", FontWeight = Microsoft.UI.Text.FontWeights.Normal });
            words.Children.Add(Look.Row(5, sign, status, null));
        }

        var view = new Grid { Children = { open, words } };
        AutomationProperties.SetAutomationId(view, $"home.mosaic[{index}]");
        if (card.New.Length > 0)
        {
            var pill = _look.Pill(card.New, _look.Brush("New"), _look.OnNew);
            Corner(pill, HorizontalAlignment.Left, VerticalAlignment.Top);
            pill.IsHitTestVisible = false;
            view.Children.Add(pill);
        }
        Button? mark = null;
        if (allCaughtUp)
        {
            var check = Look.Dot(26, _look.IsContrast ? _look.Brush("Label") : CoverPicture.Badge(), Look.Check(12, _look.OnFill));
            Corner(check, HorizontalAlignment.Right, VerticalAlignment.Top);
            check.IsHitTestVisible = false;
            view.Children.Add(check);
        }
        else if (!small && hasLessons && card.MarkTarget is not null)
        {
            Func<PointerSpot?> pressed = null!;
            mark = Look.Filled(Look.Check(11, _look.Brush("OkInk")), $"{card.MarkLabel}, {card.Name}", $"home.course.attendance[{index}]", _look.Brush("LayerSolid"), () => _session.Mark(card, pressed()),
                new SolidColorBrush(Look.Over(_look.Brush("OkBackground").Color, _look.Brush("LayerSolid").Color))); // solid like its ground, or it flashes
            pressed = PointerPresses.Of(mark);
            Look.Round(mark, 28);
            Corner(mark, HorizontalAlignment.Right, VerticalAlignment.Top);
            (mark.Tag, mark.Opacity, mark.IsHitTestVisible) = ($"mark {card.Id}", 0, false); // a tap must not find what is not seen
            ToolTipService.SetToolTip(mark, card.MarkLabel);
            view.Children.Add(mark);
        }
        if (card.Next is { } next && hasLessons)
        {
            double side = size switch { HomeTileSize.ExtraLarge => 48, HomeTileSize.Large => 40, HomeTileSize.Medium => 34, _ => 30 };
            var play = Look.Filled(Look.Icon("\uF5B0", small ? 11 : 14, _look.OnWhite), $"{next.Label}, {card.Name}", $"home.course.play[{index}]", _look.IsContrast ? _look.OnFill : new SolidColorBrush(_look.OnFill.Color) { Opacity = .94 }, () => _session.Play(card), _look.OnFill);
            Look.Round(play, side);
            Corner(play, HorizontalAlignment.Right, VerticalAlignment.Bottom);
            play.Tag = $"play {card.Id}";
            ToolTipService.SetToolTip(play, next.Label);
            view.Children.Add(play);
            words.Margin = new Thickness(inset, inset, inset + side + 4, inset);
        }

        bool moves = new Windows.UI.ViewManagement.UISettings().AnimationsEnabled;
        if (moves) cover.ScaleTransition = new Vector3Transition { Duration = TimeSpan.FromMilliseconds(600) };
        if (moves && mark is not null) mark.OpacityTransition = new ScalarTransition { Duration = TimeSpan.FromMilliseconds(200) };
        bool hover = false, focus = false;
        view.PointerEntered += (_, _) => { hover = true; Lift(); };
        view.PointerExited += (_, _) => { hover = false; Lift(); };
        view.PointerCanceled += (_, _) => { hover = false; Lift(); };
        view.GotFocus += (_, _) => { focus = true; Lift(); };
        view.LostFocus += (_, _) => { focus = false; Lift(); };
        return view;

        void Lift()
        {
            if (mark is not null) (mark.Opacity, mark.IsHitTestVisible) = (hover || focus ? 1 : 0, hover || focus);
            if (!moves) return;
            cover.CenterPoint = new((float)cover.ActualWidth / 2, (float)cover.ActualHeight / 2, 0);
            cover.Scale = new(hover ? 1.05f : 1);
        }

        TextBlock White(string text, string style, double opacity = 1)
        {
            var block = _look.Text(text, style);
            (block.Foreground, block.Opacity) = (_look.OnFill, _look.IsContrast ? 1 : opacity);
            return block;
        }

        void Corner(FrameworkElement part, HorizontalAlignment x, VerticalAlignment y) => (part.HorizontalAlignment, part.VerticalAlignment, part.Margin) = (x, y, new Thickness(inset));
    }
}
