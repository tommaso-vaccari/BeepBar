using BeepBar.App;

namespace BeepBar.Tests;

/// <summary>Which addresses the sign-in window follows, as LoginWindowController on the Mac.</summary>
public sealed class SignInFlowTests
{
    private const string Token = "moodlemobile://token=c2l0ZTo6OnRva2Vu";
    private static readonly MoodleSite Polimi = MoodleSite.With(null);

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
        Assert.Equal(SignInStep.Done, flow.Next(Token));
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
        var stem = MoodleSite.With("unipd-stem");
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

    /// <summary>The list is the Core's: a site that changes there must change here.</summary>
    [Fact]
    public void The_sites_are_those_of_the_Core()
    {
        string source = File.ReadAllText(Path.Combine(RepositoryRoot(), "Sources", "BeepbarCore", "Network", "MoodleSite.swift"));
        var core = System.Text.RegularExpressions.Regex.Matches(source, "id: \"([^\"]+)\",\\s*university: \\.\\w+,\\s*areaName: (?:nil|\"[^\"]*\"),\\s*baseURL: URL\\(string: \"([^\"]+)\"")
            .Select(match => (match.Groups[1].Value, match.Groups[2].Value)).ToArray();
        Assert.Equal(8, core.Length);
        Assert.Equal(core, MoodleSite.All.Select(site => (site.Id, site.Home)));
    }

    [Fact]
    public void The_addresses_are_those_of_the_Core()
    {
        Assert.Equal("https://webeep.polimi.it/auth/shibboleth/index.php", Polimi.LoginUri);
        Assert.Equal("https://webeep.polimi.it/admin/tool/mobile/launch.php?service=moodle_mobile_app&passport=p", Polimi.LaunchUri("p"));
    }

    private static string RepositoryRoot([System.Runtime.CompilerServices.CallerFilePath] string file = "") =>
        Path.GetFullPath(Path.Combine(Path.GetDirectoryName(file)!, "..", "..", ".."));
}
