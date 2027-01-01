using System.Drawing;
using BeepBar.App;
using BeepBar.Core.Interop.Contract;
using Microsoft.Extensions.Time.Testing;

namespace BeepBar.Tests;

public class TourTests
{
    private const int Welcome = 0, Looks = 1, Agents = 2, Sidebar = 4, News = 8, Finale = 9;
    private readonly FakeTimeProvider _time = new();
    private readonly FakeDispatcher _ui = new();
    private readonly List<bool> _demos = [];
    private readonly TourState _tour;
    private bool _calm;
    private int _ended;

    public TourTests()
    {
        _tour = new(ContractJson.Parse<TourModel>(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "ContractFixtures", "tour", "Tour.json"))), _time, _ui, () => _calm);
        _tour.Demo += _demos.Add;
        _tour.Ended += () => _ended++;
    }

    private TourFrame Shown => _tour.Shown!;

    private void Open(int step)
    {
        _tour.Start();
        while (Shown.Step.Index < step) _tour.Next();
    }

    private void Pass(int milliseconds)
    {
        // The script sets one timer after the other.
        for (int i = 0; i < milliseconds; i += 50)
        {
            _time.Advance(TimeSpan.FromMilliseconds(50));
            _ui.Pump();
        }
    }

    [Fact]
    public void It_goes_through_every_step_and_ends_once()
    {
        _tour.Start();
        _tour.Back();
        Assert.Equal(Welcome, Shown.Step.Index);
        _tour.Next();
        _tour.Back();
        Assert.Equal(Welcome, Shown.Step.Index);
        Open(Finale);
        Assert.Equal(0, _ended);
        _tour.Next();
        _tour.Next();
        _tour.End();
        Assert.Null(_tour.Shown);
        Assert.Equal(1, _ended);
    }

    [Fact]
    public void Labels_come_one_by_one_and_the_cursor_is_on_its_way_to_each()
    {
        Open(Sidebar);
        Assert.Null(Shown.Cursor);
        Pass(200);
        Assert.Equal((0, "sidebar.home", 900), (Shown.Tag, Shown.Cursor, Shown.CursorTime.TotalMilliseconds));
        Pass(900);
        Assert.Equal((1, "sidebar.watchlist", 800), (Shown.Tag, Shown.Cursor, Shown.CursorTime.TotalMilliseconds));
        Pass(3600);
        Assert.Equal((5, "sidebar.unsynced"), (Shown.Tag, Shown.Cursor));
    }

    [Fact]
    public void A_cue_of_the_step_before_is_dropped()
    {
        Open(Sidebar);
        _time.Advance(TimeSpan.FromMilliseconds(250)); // its timer has fired, and waits for the UI thread
        Assert.Equal(1, _ui.Pending);
        _tour.Next();
        var shown = Shown;
        _ui.Pump();
        Assert.Same(shown, Shown);
        _tour.End();
        Pass(8000);
        Assert.Null(_tour.Shown);
        Assert.Equal(0, _ui.Pending);
    }

    [Fact]
    public void The_news_show_the_click_and_then_the_notification()
    {
        Open(News);
        Pass(1900);
        Assert.Equal((1, 1, false), (Shown.Ripple, Shown.Tag, Shown.Notification));
        Pass(1900);
        Assert.True(Shown.Notification);
    }

    [Fact]
    public void Without_animations_a_step_is_complete_at_once_and_plays_nothing()
    {
        _calm = true;
        Open(Looks);
        Assert.Equal((true, 3, 0, null), (Shown.IsFinal, Shown.Tag, Shown.Ripple, Shown.Cursor));
        _tour.End();
        Open(News);
        Assert.True(Shown.Notification);
        Pass(8000);
        Assert.Empty(_demos);
    }

    [Fact]
    public void The_look_comes_first_and_the_agents_second() // #985
    {
        var order = new List<string>();
        _tour.Start();
        while (order.Count < 20 && _tour.Shown is { } frame)
        {
            order.Add(frame.Step.Id);
            _tour.Next();
        }
        Assert.Equal(["welcome", "aspetto", "agenti", "barra", "laterale", "lezioni", "materiali", "lezione", "novita", "fine"], order);
    }

    [Fact]
    public void The_step_of_the_agents_can_be_tried_and_does_nothing_by_itself() // #985
    {
        Open(Agents);
        Assert.Equal((TourStepsItemScene.SettingsAgents, true, "settings.agents"), (Shown.Step.Scene, Shown.Step.Interactive, Shown.Step.Phases[0].Target));
        Assert.All(Shown.Step.Script, cue => Assert.Null(cue.Action));
        Pass(8000);
        Assert.Equal(2, Shown.Tag);
        Assert.Empty(_demos);
    }

    [Fact]
    public void The_palette_of_the_demo_is_put_back_by_the_script()
    {
        Open(Looks);
        Pass(1900);
        Assert.Equal([true], _demos);
        Pass(3000);
        Assert.Equal([true, false], _demos);
        _tour.End();
        Assert.Equal([true, false], _demos);
    }

    [Theory]
    [InlineData(0)] // next
    [InlineData(1)] // back
    [InlineData(2)] // skip
    [InlineData(3)] // the user chose one
    public void The_palette_of_the_demo_is_put_back_when_the_step_is_left(int how)
    {
        Open(Looks);
        Pass(2000);
        if (how == 0) _tour.Next(); else if (how == 1) _tour.Back(); else if (how == 2) _tour.End(); else _tour.Settle();
        Pass(8000);
        Assert.Equal([true, false], _demos);
    }

    [Fact]
    public void A_choice_of_the_user_ends_the_script_before_it_shows_another_palette()
    {
        Open(Looks);
        Pass(500);
        _tour.Settle();
        Assert.True(Shown.IsFinal);
        Pass(8000);
        Assert.Empty(_demos);
    }

    // ----- Places -----

    private static readonly SizeF Window = new(1328, 808), Card = new(340, 180);

    private static TourPlaces Place(RectangleF? hole, TourStepsItemAnchor anchor, SizeF? window = null, params TourLabel[] labels) => TourLayout.Place(window ?? Window, hole, Card.Width, _ => Card.Height, anchor, labels);

    [Fact]
    public void The_card_is_beside_the_cut_out()
    {
        Assert.Equal(new RectangleF(494, 314, 340, 180), Place(null, TourStepsItemAnchor.Center).Card);
        Assert.Equal(288, Place(new(0, 40, 272, 768), TourStepsItemAnchor.Leading).Card.X);
        Assert.Equal(804, Place(new(804, 250, 500, 540), TourStepsItemAnchor.Trailing).Card.Right + TourLayout.Margin);
        Assert.Equal(136, Place(new(272, 40, 1056, 80), TourStepsItemAnchor.Center).Card.Y); // below the toolbar
    }

    [Theory]
    [InlineData(1328, 808)]
    [InlineData(1024, 600)]
    [InlineData(560, 400)]
    public void Everything_stays_in_the_window_and_the_card_covers_no_label_when_there_is_room(int width, int height)
    {
        var window = new SizeF(width, height);
        var hole = new RectangleF(0, 40, 272, height - 40);
        var labels = Enumerable.Range(0, 5).Select(i => new TourLabel(new(6, 60 + 38 * i, 260, 36), new(220, 28), TourStepsItemTagsItemSide.Left)).ToArray();
        var places = Place(hole, TourStepsItemAnchor.Leading, window, labels);
        foreach (var place in places.Labels.Select(label => label.Place).Append(places.Card)) Assert.True(new RectangleF(0, 0, width, height).Contains(place), $"{place}");
        if (height < 600) return;
        Assert.DoesNotContain(places.Labels, label => label.Place.IntersectsWith(places.Card));
        Assert.False(hole.IntersectsWith(places.Card));
    }

    [Fact]
    public void A_narrow_side_gets_a_narrow_card()
    {
        var card = TourLayout.Place(Window, new RectangleF(272, 166, 1056, 642), 340, width => width < 300 ? 260 : 180, TourStepsItemAnchor.Center, []).Card;
        Assert.Equal((16f, 256f, 260f), (card.X, card.Right, card.Height));
    }

    [Fact]
    public void Two_labels_of_one_element_do_not_touch()
    {
        var label = new TourLabel(new(820, 400, 460, 44), new(200, 28), TourStepsItemTagsItemSide.Right);
        var labels = Place(new(804, 250, 500, 540), TourStepsItemAnchor.Trailing, null, label, label).Labels;
        Assert.False(labels[0].Place.IntersectsWith(labels[1].Place));
    }

    [Fact]
    public void The_label_of_a_toolbar_is_under_it()
    {
        var hole = new RectangleF(272, 40, 1056, 80);
        var places = Place(hole, TourStepsItemAnchor.Center, null, new TourLabel(new(1130, 60, 110, 40), new(170, 28), TourStepsItemTagsItemSide.Right, IsUnder: true));
        Assert.Equal(new RectangleF(1130, 126, 170, 28), places.Labels.Single().Place);
        Assert.False(places.Card.IntersectsWith(places.Labels.Single().Place));
    }

    [Fact]
    public void A_label_without_room_beside_its_element_goes_under_the_title_bar()
    {
        var (place, side) = Place(new(1096, 0, 44, 40), TourStepsItemAnchor.Leading, null, new TourLabel(new(1100, 4, 36, 32), new(190, 28), TourStepsItemTagsItemSide.Left)).Labels.Single();
        Assert.Equal(TourStepsItemTagsItemSide.Neutral, side);
        Assert.True(place.Y >= TourLayout.Top);
    }
}
