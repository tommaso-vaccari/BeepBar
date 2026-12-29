using BeepBar.App;

namespace BeepBar.Tests;

public sealed class CrashMarkerTests : IDisposable
{
    private static readonly DateTimeOffset Boot = new(2026, 12, 22, 8, 0, 0, TimeSpan.Zero);
    private readonly DirectoryInfo _folder = Directory.CreateTempSubdirectory("beepbar-marker-");
    private string MarkerPath => Path.Combine(_folder.FullName, "data", "running.json");
    private CrashMarker NewMarker() => new(MarkerPath);

    public void Dispose() => _folder.Delete(recursive: true);

    [Fact]
    public void First_launch_reports_nothing() => Assert.Null(NewMarker().Begin("4.1.0", Boot.AddHours(1), Boot));

    [Fact]
    public void A_clean_exit_reports_nothing()
    {
        var marker = NewMarker();
        marker.Begin("4.1.0", Boot.AddHours(1), Boot);
        marker.End();
        Assert.Null(NewMarker().Begin("4.1.0", Boot.AddHours(2), Boot));
    }

    [Fact]
    public void A_run_that_never_ended_is_reported_once_with_its_own_version()
    {
        NewMarker().Begin("4.1.0", Boot.AddHours(1), Boot);
        var marker = NewMarker();
        var report = marker.Begin("4.1.1", Boot.AddHours(2), Boot);
        Assert.Equal(new CrashReport("4.1.0", Boot.AddHours(1), null), report);
        marker.Offered();
        marker.End();
        Assert.Null(NewMarker().Begin("4.1.1", Boot.AddHours(3), Boot));
    }

    [Fact]
    public void A_report_waits_for_a_run_that_can_show_it()
    {
        NewMarker().Begin("4.1.0", Boot.AddHours(1), Boot);
        for (int hour = 2; hour < 4; hour++) // restarted in the background, no window opened
        {
            var quiet = NewMarker();
            Assert.Equal(Boot.AddHours(1), quiet.Begin("4.1.0", Boot.AddHours(hour), Boot)?.StartedAt);
            quiet.End();
        }
        // Also after a restart of Windows: that it was a crash is already known.
        Assert.Equal(Boot.AddHours(1), NewMarker().Begin("4.1.0", Boot.AddHours(9), bootedAt: Boot.AddHours(8))?.StartedAt);
    }

    [Fact]
    public void A_power_cut_is_not_a_crash()
    {
        NewMarker().Begin("4.1.0", Boot.AddHours(1), Boot);
        Assert.Null(NewMarker().Begin("4.1.0", Boot.AddHours(3), bootedAt: Boot.AddHours(2)));
    }

    [Fact]
    public void A_recorded_exception_is_reported_even_after_a_restart_and_without_its_message()
    {
        var marker = NewMarker();
        marker.Begin("4.1.0", Boot.AddHours(1), Boot);
        marker.Record(Thrown(@"C:\Users\someone\secret.pdf"));
        marker.Record(new ArgumentException("a consequence of the first"));
        var report = NewMarker().Begin("4.1.0", Boot.AddHours(3), bootedAt: Boot.AddHours(2));
        Assert.Contains("InvalidOperationException", report!.Error);
        Assert.Contains(nameof(Thrown), report.Error);
        Assert.DoesNotContain("someone", report.Error);
        Assert.DoesNotContain(".cs", report.Error); // no source paths of the build machine
    }

    [Theory]
    [InlineData("")]
    [InlineData("not json")]
    [InlineData("null")]
    [InlineData("{}")]
    public void A_damaged_marker_never_stops_the_launch(string content)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(MarkerPath)!);
        File.WriteAllText(MarkerPath, content);
        Assert.Null(NewMarker().Begin("4.1.0", Boot.AddHours(1), Boot));
        Assert.NotNull(NewMarker().Begin("4.1.0", Boot.AddHours(2), Boot));
    }

    [Fact]
    public void An_unwritable_location_never_stops_the_launch_or_the_quit()
    {
        File.WriteAllText(Path.Combine(_folder.FullName, "file"), "");
        var marker = new CrashMarker(Path.Combine(_folder.FullName, "file", "running.json"));
        Assert.Null(marker.Begin("4.1.0", Boot.AddHours(1), Boot));
        marker.Record(new InvalidOperationException());
        marker.End();
    }

    [Fact]
    public void The_issue_link_carries_the_report_and_stays_short()
    {
        var report = new CrashReport("4.1.0", Boot, "System.InvalidOperationException & more\n" + new string('x', 20_000));
        Uri uri = CrashMarker.IssueUri(report, "10.0.26300", "X64");
        Assert.StartsWith("https://github.com/tommaso-vaccari/BeepBar/issues/new?title=", uri.AbsoluteUri);
        Assert.InRange(uri.AbsoluteUri.Length, 1, 6000);
        string body = Uri.UnescapeDataString(uri.Query);
        Assert.Contains("BeepBar 4.1.0", body);
        Assert.Contains("10.0.26300", body);
        Assert.Contains("InvalidOperationException & more", body);
        Assert.Equal(2, uri.Query.Split('&').Length); // title and body only: the report's own & is escaped
    }

    private static Exception Thrown(string message)
    {
        try { throw new InvalidOperationException(message); } catch (InvalidOperationException e) { return e; }
    }
}
