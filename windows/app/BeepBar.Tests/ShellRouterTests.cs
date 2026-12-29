using BeepBar.App;

namespace BeepBar.Tests;

public class ShellRouterTests
{
    private static readonly ShellPage Home = ShellPage.Home, News = new(ShellPageKind.News), Watchlist = new(ShellPageKind.Watchlist);

    [Fact]
    public void Back_returns_to_the_pages_in_reverse_order()
    {
        var router = new ShellRouter();
        Assert.False(router.CanGoBack(_ => true));
        router.Go(News);
        router.Go(ShellPage.Course(101));
        router.Back(_ => true);
        Assert.Equal(News, router.Page);
        router.Back(_ => true);
        Assert.Equal((Home, false), (router.Page, router.CanGoBack(_ => true)));
        router.Back(_ => true);
        Assert.Equal(Home, router.Page);
    }

    [Fact]
    public void Opening_the_open_page_adds_no_step_back()
    {
        var router = new ShellRouter();
        router.Go(Home);
        Assert.False(router.CanGoBack(_ => true));
    }

    [Fact]
    public void Back_skips_pages_that_are_gone_and_never_looks_like_a_dead_click()
    {
        var router = new ShellRouter();
        router.Go(News);
        router.Go(ShellPage.Course(101));
        router.Go(News);
        router.Back(page => page != ShellPage.Course(101)); // News, under the course, is where we are
        Assert.Equal((Home, false), (router.Page, router.CanGoBack(_ => true)));
    }

    [Fact]
    public void Nothing_happens_when_every_page_behind_is_gone()
    {
        var router = new ShellRouter();
        router.Go(ShellPage.Course(101));
        router.Go(News);
        router.Back(page => page == News);
        Assert.Equal((News, false), (router.Page, router.CanGoBack(_ => true)));
    }

    [Fact]
    public void A_replaced_page_is_not_behind_the_next_one()
    {
        var router = new ShellRouter();
        router.Go(News);
        router.Replace(ShellPage.Course(101));
        router.Replace(News);
        router.Back(_ => true);
        Assert.Equal((Home, false), (router.Page, router.CanGoBack(_ => true)));
    }

    [Fact]
    public void The_history_is_bounded()
    {
        var router = new ShellRouter();
        for (int i = 0; i < 2 * ShellRouter.HistoryLimit; i++) router.Go(i % 2 == 0 ? Watchlist : News);
        int steps = 0;
        while (router.CanGoBack(_ => true)) { router.Back(_ => true); steps++; }
        Assert.Equal(ShellRouter.HistoryLimit, steps);
    }
}
