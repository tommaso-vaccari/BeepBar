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
    [InlineData("4.1.1", null, false, 2, 71, true, true)]
    [InlineData("4.1.1", null, false, 0, 72, true)] // for days, and somebody to ask
    [InlineData("4.1.1", null, false, 2, 72)] // nothing open, first try
    [InlineData("4.1.1", null, false, 0, 72, false, true)] // nothing open, put off before (#865)
    [InlineData("4.1.1", null, false, 0, null, true)] // never checked
    [InlineData("4.1.1", null, false, 0, -1, true)] // the clock was put back
    [InlineData("4.1.1", "4.1.1", true, 0)] // tried, and still there
    [InlineData("4.1.2", "4.1.1", true, 1)]
    [InlineData("4.1.0", null, true, 0)] // nothing new
    [InlineData("4.0.9", null, true, 0)]
    [InlineData(null, null, true, 0)] // the feed was not read
    public void A_new_version_installs_itself_once_and_only_while_nobody_uses_BeepBar(string? offered, string? tried, bool isIdle, int step, int? hoursAgo = 8, bool isSeen = false, bool wasPutOff = false) =>
        Assert.Equal((UpdateStep)step, UpdateSchedule.Next(offered is null ? null : Version.Parse(offered), new Version(4, 1, 0), tried, isIdle, isSeen, wasPutOff, UpdateSchedule.IsOverdue(hoursAgo is { } ago ? Now.AddHours(-ago) : null, Now)));

    [Fact]
    public void Disabling_checks_during_a_download_revokes_unattended_installation()
    {
        var before = new ShellPreferences(ChecksForUpdates: true, InstallsUpdates: true);
        Assert.True(UpdateSchedule.CanInstallAlone(before));
        var after = before with { ChecksForUpdates = false };
        Assert.False(UpdateSchedule.CanInstallAlone(after));
        Assert.True(UpdateSchedule.CanInstallAlone(after with { ChecksForUpdates = true }));
        Assert.False(UpdateSchedule.CanInstallAlone(before with { InstallsUpdates = false }));
    }

    [Fact]
    public async Task An_action_that_fails_does_not_stop_the_ones_after_it() // #918
    {
        bool ran = false;
        var failed = UpdateSchedule.After(Task.CompletedTask, () => throw new InvalidOperationException());
        await UpdateSchedule.After(failed, () => ran = true);
        Assert.True(ran);
    }

    [Fact]
    public async Task Nothing_runs_after_a_start_that_failed()
    {
        bool ran = false;
        var next = UpdateSchedule.After(Task.FromException(new InvalidOperationException()), () => ran = true);
        await Assert.ThrowsAsync<TaskCanceledException>(() => next);
        Assert.False(ran);
    }

    [Fact]
    public void An_installer_that_will_not_be_installed_is_deleted()
    {
        string folder = Directory.CreateTempSubdirectory().FullName;
        try
        {
            string installer = Path.Combine(folder, "BeepBar.msi");
            File.WriteAllText(installer, "");
            UpdateSchedule.Discard(installer);
            Assert.False(File.Exists(installer));
            UpdateSchedule.Discard(installer); // gone already: nothing to say
        }
        finally { Directory.Delete(folder, recursive: true); }
    }

    /// <summary>The tries of one process that is never seen, an hour apart, as AppHost makes them.</summary>
    private static (int Hour, UpdateStep Step) FirstNotLater(int lastCheckHoursAgo)
    {
        DateTimeOffset? since = null, last = Now.AddHours(-lastCheckHoursAgo);
        var offered = new Version(4, 1, 1);
        for (int hour = 0; ; hour++)
        {
            var now = Now.AddHours(hour);
            var step = UpdateSchedule.Next(offered, new Version(4, 1, 0), null, false, false, hour > 0, UpdateSchedule.IsOverdue(since ?? last, now));
            since = UpdateSchedule.Since(step, offered, since, last, now);
            if (step != UpdateStep.Later || hour > 100) return (hour, step);
        }
    }

    [Theory]
    [InlineData(8, 64)] // never idle: three days after the last check (#865)
    [InlineData(200, 1)] // off for days: not at the first try
    public void A_BeepBar_that_is_never_free_asks_after_three_days(int lastCheckHoursAgo, int hour) =>
        Assert.Equal((hour, UpdateStep.Ask), FirstNotLater(lastCheckHoursAgo));

    [Fact]
    public void Downloads_dropped_again_and_again_end_in_a_question()
    {
        DateTimeOffset? since = null;
        var offered = new Version(4, 1, 1);
        string? tried = null;
        int downloads = 0;
        // A check every eight hours that finds BeepBar free, and a download that finds it in use.
        for (var now = Now; ; now = now.Add(UpdateSchedule.Interval))
        {
            var step = UpdateSchedule.Next(offered, new Version(4, 1, 0), tried, true, false, false, false);
            since = UpdateSchedule.Since(step, offered, since, now - UpdateSchedule.Interval, now);
            if (step == UpdateStep.Ask) break;
            tried = UpdateSchedule.TriesAgain(since, now) ? null : offered.ToString();
            Assert.True(++downloads <= 10);
        }
        Assert.Equal(10, downloads); // at 0, 8, ... 72 hours
        Assert.Null(since);
    }

    [Theory]
    [InlineData(0, true, null)] // asked: nothing waits
    [InlineData(2, false, 5)] // the feed was not read
    [InlineData(1, true, 5)] // a newer version does not start again
    public void An_update_waits_from_the_first_time_it_was_put_off(int step, bool wasRead, int? hoursAgo) =>
        Assert.Equal(hoursAgo is { } ago ? Now.AddHours(-ago) : null, UpdateSchedule.Since((UpdateStep)step, wasRead ? new Version(4, 1, 1) : null, Now.AddHours(-5), Now.AddHours(-8), Now));

    [Fact]
    public void A_failed_check_is_tried_again_and_a_failed_decision_asks()
    {
        int again = 0;
        UpdateSchedule.Attempt(() => throw new InvalidOperationException(), () => again++);
        Assert.Equal(1, again);
        Assert.Equal(UpdateStep.Ask, UpdateSchedule.OrAsk(() => throw new ObjectDisposedException("engine")));
    }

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

    [Theory]
    [InlineData(false, null, false)]
    [InlineData(true, null, true)]
    [InlineData(false, 1, true)]   // put off by an earlier process
    public void A_saved_waiting_time_counts_as_put_off(bool inThisProcess, int? hoursAgo, bool expected) =>
        Assert.Equal(expected, UpdateSchedule.WasPutOff(inThisProcess, hoursAgo is { } hours ? DateTimeOffset.UnixEpoch.AddHours(-hours) : null));

    /// <summary>Sessions of less than an hour, always in use at their first check: the update is asked about after three days.</summary>
    [Fact]
    public void Short_sessions_are_asked_once_the_wait_is_over()
    {
        Version offered = new(4, 1, 2), current = new(4, 1, 1);
        DateTimeOffset? since = null;
        List<UpdateStep> steps = [];
        for (int day = 0; day < 4; day++)
        {
            var now = DateTimeOffset.UnixEpoch.AddDays(day);
            var step = UpdateSchedule.Next(offered, current, tried: null, isIdle: false, isSeen: true, UpdateSchedule.WasPutOff(false, since), UpdateSchedule.IsOverdue(since ?? now, now));
            since = UpdateSchedule.Since(step, offered, since, now, now);
            steps.Add(step);
        }
        Assert.Equal([UpdateStep.Later, UpdateStep.Later, UpdateStep.Later, UpdateStep.Ask], steps);
    }

    [Theory]
    [InlineData(false, false, false, false)] // nothing yet
    [InlineData(false, false, true, true)]   // no network: the limit
    [InlineData(true, false, false, true)]   // nothing new, window closed
    [InlineData(false, true, true, false)]   // a new version: the limit no longer counts
    [InlineData(true, true, false, true)]    // answered
    public void A_BeepBar_that_cannot_run_waits_for_the_answer(bool isAnswered, bool isFound, bool isTimeUp, bool isOver)
    {
        TaskCompletionSource answered = new(), found = new(), limit = new();
        if (isAnswered) answered.SetResult();
        if (isFound) found.SetResult();
        if (isTimeUp) limit.SetResult();
        Assert.Equal(isOver, UpdateSchedule.Answered(answered.Task, found.Task, limit.Task).IsCompleted);
    }
}
