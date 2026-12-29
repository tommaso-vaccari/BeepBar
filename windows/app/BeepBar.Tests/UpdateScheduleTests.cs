using BeepBar.App;

namespace BeepBar.Tests;

public sealed class UpdateScheduleTests
{
    private static readonly DateTimeOffset Now = new(2026, 12, 2, 10, 43, 0, TimeSpan.Zero);

    [Theory]
    [InlineData(null, 0)] // never
    [InlineData(0.0, 8)]
    [InlineData(3.0, 5)]
    [InlineData(8.0, 0)]
    [InlineData(100.0, 0)] // the computer was off
    [InlineData(-1.0, 0)] // the clock was put back
    public void The_next_check_is_eight_hours_after_the_last(double? hoursAgo, double hours) =>
        Assert.Equal(TimeSpan.FromHours(hours), UpdateSchedule.Wait(hoursAgo is { } ago ? Now.AddHours(-ago) : null, Now));

    [Theory]
    [InlineData("4.1.1", null, true, 1)]
    [InlineData("4.1.1", null, true, 1, 100)] // the computer was off
    [InlineData("4.1.1", null, false, 2)] // in use
    [InlineData("4.1.1", null, false, 2, 71)]
    [InlineData("4.1.1", null, false, 0, 72)] // for days: better to ask
    [InlineData("4.1.1", null, false, 0, null)] // never checked
    [InlineData("4.1.1", null, false, 0, -1)] // the clock was put back
    [InlineData("4.1.1", "4.1.1", true, 0)] // tried, and still there
    [InlineData("4.1.2", "4.1.1", true, 1)]
    [InlineData("4.1.0", null, true, 0)] // nothing new
    [InlineData("4.0.9", null, true, 0)]
    [InlineData(null, null, true, 0)] // the feed was not read
    public void A_new_version_installs_itself_once_and_only_while_nobody_uses_BeepBar(string? offered, string? tried, bool isIdle, int step, int? hoursAgo = 8) =>
        Assert.Equal((UpdateStep)step, UpdateSchedule.Next(offered is null ? null : Version.Parse(offered), new Version(4, 1, 0), tried, isIdle, UpdateSchedule.IsOverdue(hoursAgo is { } ago ? Now.AddHours(-ago) : null, Now)));

    [Fact]
    public void The_feed_offers_the_newest_version_for_this_computer()
    {
        static string Item(string version, string system, string minimum) => $"""
            <item><sparkle:version>{version}</sparkle:version><sparkle:minimumSystemVersion>{minimum}</sparkle:minimumSystemVersion>
            <enclosure url="https://example.invalid/a.msi" sparkle:os="{system}" sparkle:version="{version}"/></item>
            """;
        string items = Item("4.1.9", "windows-x64", "10.0.19041") + Item("4.1.10", "windows-x64", "10.0.19041") + Item("4.2.0", "windows-arm64", "10.0.19041")
            + Item("5.0.0", "windows-x64", "12.0") + Item("new", "windows-x64", "10.0.19041");
        Version? Newest(string content) => UpdateFeed.Newest(new MemoryStream(System.Text.Encoding.UTF8.GetBytes(content)), "windows-x64", new Version(10, 0, 26300));
        string Feed(string content) => $"""<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>{content}</channel></rss>""";
        Assert.Equal(new Version(4, 1, 10), Newest(Feed(items)));
        Assert.Null(Newest(Feed("")));
        Assert.Throws<System.Xml.XmlException>(() => Newest("<!DOCTYPE rss [<!ENTITY a \"b\">]>" + Feed(items)));
    }
}
