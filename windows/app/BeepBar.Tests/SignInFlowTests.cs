using BeepBar.App;
using BeepBar.Core.Interop.Contract;
using Microsoft.Extensions.Time.Testing;

namespace BeepBar.Tests;

/// <summary>Which addresses the sign-in window follows, as LoginWindowController on the Mac.</summary>
public sealed class SignInFlowTests
{
    private const string Token = "moodlemobile://token=c2l0ZTo6OnRva2Vu";
    private static readonly IReadOnlyList<MoodleUniversity> Sites = MoodleSites.From(ContractJson.Parse<SitesModel>(SitesJson()));
    private static readonly MoodleSite Polimi = Sites.With("polimi")!;

    private static string SitesJson()
    {
        using var sites = new StreamReader(typeof(SignInFlowTests).Assembly.GetManifestResourceStream("BeepBar.Harness.Sites.json")!);
        return sites.ReadToEnd();
    }

    private static SignInFlow Launching(MoodleSite site)
    {
        var flow = new SignInFlow(site);
        Assert.Equal(SignInStep.Launch, flow.Next(site.Home + "/my/"));
        return flow;
    }

    [Fact]
    public void The_token_ends_it_once()
    {
        var flow = Launching(Polimi);
        Assert.Equal(SignInStep.Allow, flow.Next(Polimi.LaunchUri("p")));
        Assert.False(flow.IsFinished);
        Assert.Equal(SignInStep.Done, flow.Next(Token));
        Assert.True(flow.IsFinished);
        Assert.Equal(SignInStep.Cancel, flow.Next(Token));
        Assert.Equal(SignInStep.Cancel, flow.Next(Polimi.LoginUri));
        Assert.False(flow.Retry());
    }

    [Fact]
    public void A_token_that_nobody_asked_for_is_ignored()
    {
        var flow = new SignInFlow(Polimi);
        Assert.Equal(SignInStep.Cancel, flow.Next(Token));
        Assert.Equal(SignInStep.Launch, flow.Next(Polimi.Home + "/my"));
    }

    [Theory]
    [InlineData("http://webeep.polimi.it/my/")]
    [InlineData("file:///C:/Windows/win.ini")]
    [InlineData("javascript:alert(1)")]
    [InlineData("ms-settings:startupapps")]
    [InlineData("not an address")]
    public void Only_https_is_followed(string address) => Assert.Equal(SignInStep.Cancel, new SignInFlow(Polimi).Next(address));

    [Theory]
    [InlineData("https://aunicalogin.polimi.it/aunicalogin/getservizio.xml")]
    [InlineData("https://webeep.polimi.it/")]
    [InlineData("https://webeep.polimi.it/my/courses.php")]
    [InlineData("https://webeep.polimi.it.example.com/my/")]
    [InlineData("https://example.com/my/")]
    public void Another_page_is_not_the_end_of_the_sign_in(string address) => Assert.Equal(SignInStep.Allow, new SignInFlow(Polimi).Next(address));

    [Fact]
    public void Padova_lands_on_the_front_page_too()
    {
        var stem = Sites.With("unipd-stem")!;
        Assert.Equal(SignInStep.Launch, new SignInFlow(stem).Next("https://stem.elearning.unipd.it/"));
    }

    [Fact]
    public void It_tries_again_twice_and_a_page_that_loads_starts_the_count_over()
    {
        var flow = new SignInFlow(Polimi);
        Assert.True(flow.Retry());
        Assert.True(flow.Retry());
        Assert.False(flow.Retry());
        flow.Loaded();
        Assert.True(flow.Retry());
    }

    [Fact]
    public void Starting_over_needs_the_landing_page_again()
    {
        var flow = Launching(Polimi);
        flow.Restart();
        Assert.Equal(SignInStep.Cancel, flow.Next(Token));
        Assert.Equal(SignInStep.Launch, flow.Next(Polimi.Home + "/my/"));
    }

    [Fact]
    public void Only_while_the_user_signs_in_does_a_landing_page_ask_for_the_token()
    {
        var flow = new SignInFlow(Polimi);
        Assert.True(flow.IsSigningIn);
        flow = Launching(Polimi);
        Assert.False(flow.IsSigningIn);
        Assert.Equal(SignInStep.Allow, flow.Next(Polimi.Home + "/my/"));
        flow.Restart();
        Assert.True(flow.IsSigningIn);
    }

    /// <summary>Turin has many Moodles on one host: the token of one must not be asked of another.</summary>
    [Theory]
    [InlineData("/medicina", true)]
    [InlineData("/medicina/", true)]
    [InlineData("/medicina/?redirect=0", true)]
    [InlineData("/medicina/my/courses.php", true)]
    [InlineData("", false)]
    [InlineData("/", false)]
    [InlineData("/my/", false)]
    [InlineData("/lingue/my/", false)]
    [InlineData("/medicina2/my/", false)]
    [InlineData("/medicina/login/index.php", false)]
    public void A_site_in_a_folder_lands_in_its_folder(string path, bool isLanding)
    {
        var site = Sites.With("unito-medicina")!;
        Assert.Equal(isLanding ? SignInStep.Launch : SignInStep.Allow, new SignInFlow(site).Next("https://elearning.unito.it" + path));
        Assert.Equal("https://elearning.unito.it/medicina/login/index.php", site.LoginUri);
        Assert.StartsWith("https://elearning.unito.it/medicina/admin/tool/mobile/launch.php?", site.LaunchUri("p"), StringComparison.Ordinal);
    }

    /// <summary>As the contract says: https, the host of the site in any case, one final slash more or less.</summary>
    [Fact]
    public void Every_site_lands_on_its_own_pages_only()
    {
        using var document = System.Text.Json.JsonDocument.Parse(SitesJson());
        foreach (var model in document.RootElement.GetProperty("universities").EnumerateArray().SelectMany(university => university.GetProperty("sites").EnumerateArray()))
        {
            var site = Sites.With(model.GetProperty("id").GetString())!;
            string host = new Uri(site.Home).Host;
            foreach (string path in model.GetProperty("landingPaths").EnumerateArray().Select(path => path.GetString()!))
            {
                Assert.True(site.IsLanding(new Uri($"https://{host.ToUpperInvariant()}{path}")), $"{site.Id} {path}");
                Assert.True(site.IsLanding(new Uri($"https://{host}{path}/?lang=it#top")), $"{site.Id} {path}/");
                Assert.False(site.IsLanding(new Uri($"http://{host}{path}")), site.Id);
                Assert.False(site.IsLanding(new Uri($"https://{host}.example.com{path}")), site.Id);
            }
        }
    }

    [Fact]
    public void The_universities_are_those_of_the_engine_and_an_unknown_site_is_no_other()
    {
        Assert.Equal("polimi", Sites.With(null)!.Id);
        Assert.Null(Sites.With("a-university-of-tomorrow"));
        Assert.Null(Array.Empty<MoodleUniversity>().With(null));
        Assert.Empty(MoodleSites.Of(null));
        Assert.Equal(["polimi"], Sites.SelectMany(university => university.Sites).Where(site => site.IsPolimi).Select(site => site.Id));
        Assert.All(Sites, university => Assert.All(university.Sites, site => Assert.Same(university, site.University)));
        // The only ones whose session may stay when the sign-in starts again.
        Assert.Equal(["polimi", "unipd"], Sites.Where(university => university.Sites.Any(site => !site.NeedsNewSession)).Select(university => university.Id));
    }

    private static readonly TaskCompletionSource Open = new();
    private static PageCookie Cookie(string name, string domain) => new(name, "synthetic", domain, "/", Secure: true, HttpOnly: true);

    [Fact]
    public async Task The_cookies_of_Polimi_come_with_the_token_and_no_others()
    {
        PageCookie[] held = [Cookie("A", ".polimi.it"), Cookie("B", "aunicalogin.Polimi.it"), Cookie("C", "polimi.it"), Cookie("D", "evilpolimi.it"), Cookie("E", "polimi.it.example.com"), Cookie("F", "")];
        string? json = await new SignInFlow(Polimi).CookiesAsync(() => Task.FromResult<IEnumerable<PageCookie>>(held), Open.Task);
        using var document = System.Text.Json.JsonDocument.Parse(json!);
        Assert.Equal(["A", "B", "C"], document.RootElement.EnumerateArray().Select(cookie => cookie.GetProperty("name").GetString()));
        Assert.Equal("""{"name":"A","value":"synthetic","domain":".polimi.it","path":"/","secure":true,"httpOnly":true}""", document.RootElement[0].GetRawText());
        Assert.DoesNotContain("synthetic", held[0].ToString(), StringComparison.Ordinal);
    }

    [Fact]
    public async Task The_browser_of_another_university_is_not_even_asked()
    {
        bool asked = false;
        Assert.Null(await new SignInFlow(Sites.With("unipd-stem")!).CookiesAsync(() => { asked = true; return Task.FromResult<IEnumerable<PageCookie>>([]); }, Open.Task));
        Assert.False(asked);
    }

    /// <summary>The browser that is gone, before and while it is asked, and the window that closes while it does not answer.</summary>
    [Fact]
    public async Task Without_them_the_sign_in_goes_on()
    {
        var flow = new SignInFlow(Polimi);
        Assert.Null(await flow.CookiesAsync(() => throw new System.Runtime.InteropServices.COMException(), Open.Task));
        Assert.Null(await flow.CookiesAsync(() => Task.FromException<IEnumerable<PageCookie>>(new ObjectDisposedException("browser")), Open.Task));
        var closed = new TaskCompletionSource();
        var cookies = flow.CookiesAsync(() => new TaskCompletionSource<IEnumerable<PageCookie>>().Task, closed.Task);
        Assert.False(cookies.IsCompleted);
        closed.SetResult();
        Assert.Null(await cookies);
    }

    /// <summary>The window is still open, and the browser says nothing at all (#910).</summary>
    [Fact]
    public async Task A_browser_that_does_not_answer_holds_the_sign_in_for_a_moment_only()
    {
        var time = new FakeTimeProvider();
        var cookies = new SignInFlow(Polimi, time).CookiesAsync(() => new TaskCompletionSource<IEnumerable<PageCookie>>().Task, Open.Task);
        time.Advance(SignInFlow.CookieLimit - TimeSpan.FromMilliseconds(1));
        Assert.False(cookies.IsCompleted);
        time.Advance(TimeSpan.FromMilliseconds(1));
        Assert.Null(await cookies);
    }

    [Fact]
    public void The_addresses_are_those_of_the_Core()
    {
        Assert.Equal("https://webeep.polimi.it/auth/shibboleth/index.php", Polimi.LoginUri);
        Assert.Equal("https://webeep.polimi.it/admin/tool/mobile/launch.php?service=moodle_mobile_app&passport=p", Polimi.LaunchUri("p"));
    }
}
