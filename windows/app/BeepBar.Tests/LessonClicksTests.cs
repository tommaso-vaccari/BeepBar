using BeepBar.App;
using Microsoft.Extensions.Time.Testing;

namespace BeepBar.Tests;

public sealed class LessonClicksTests
{
    private readonly FakeTimeProvider _time = new();
    private static readonly PointerSpot Box = new(100, 200, 4);

    private LessonClicks Clicks() => new(_time, TimeSpan.FromMilliseconds(500));

    [Theory]
    [InlineData(100, 200, false)] // the next row slid under the pointer
    [InlineData(103, 197, false)] // the hand moved a little between the two clicks
    [InlineData(100, 205, true)]
    [InlineData(140, 200, true)]
    public void Only_a_second_click_at_the_same_place_is_dropped(double x, double y, bool counts)
    {
        var clicks = Clicks();
        Assert.True(clicks.Counts("a", Box));
        Assert.Equal(counts, clicks.Counts("b", new PointerSpot(x, y, 4)));
    }

    [Fact]
    public void Keys_and_menus_always_count_and_do_not_move_the_guard()
    {
        var clicks = Clicks();
        Assert.True(clicks.Counts("a", Box));
        Assert.True(clicks.Counts("b", null));
        Assert.False(clicks.Counts("c", Box));
    }

    [Fact]
    public void The_same_lesson_twice_and_a_later_click_both_count()
    {
        var clicks = Clicks();
        Assert.True(clicks.Counts("a", Box));
        Assert.True(clicks.Counts("a", Box));
        _time.Advance(TimeSpan.FromMilliseconds(500));
        Assert.True(clicks.Counts("b", Box));
    }
}
