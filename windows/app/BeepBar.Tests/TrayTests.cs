using System.Text.Json.Nodes;
using BeepBar.App;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;
using Microsoft.Extensions.Time.Testing;

namespace BeepBar.Tests;

public sealed class TrayTests
{
    // ----- Icon -----

    [Theory]
    [InlineData(TrayIcon.Idle, null, "idle")]
    [InlineData(TrayIcon.NeedsYou, null, "needs-choice")]
    [InlineData(TrayIcon.Retrying, null, "retrying")]
    [InlineData(TrayIcon.Dimmed, null, "offline")]
    [InlineData(TrayIcon.Cancelling, null, "syncing-000")]
    [InlineData(TrayIcon.Syncing, null, "syncing-004")]   // the total is not known yet: a sliver, as on the Mac
    [InlineData(TrayIcon.Syncing, 0.0, "syncing-000")]
    [InlineData(TrayIcon.Syncing, 0.14, "syncing-004")]
    [InlineData(TrayIcon.Syncing, 0.15, "syncing-025")]
    [InlineData(TrayIcon.Syncing, 0.5, "syncing-050")]
    [InlineData(TrayIcon.Syncing, 0.87, "syncing-075")]
    [InlineData(TrayIcon.Syncing, 0.88, "syncing-100")]
    [InlineData(TrayIcon.Syncing, 7.0, "syncing-100")]
    public void Each_state_has_its_icon_file(TrayIcon icon, double? progress, string file)
    {
        Assert.Equal(file, TrayState.IconFile(icon, progress));
        foreach (string theme in (string[])["light", "dark"])
            Assert.True(File.Exists(Path.Combine(AppContext.BaseDirectory, "TrayIcons", $"{file}.{theme}.ico")));
    }

    // ----- Placement: 404 x 500 DIP panel, 8 DIP gap -----

    private static readonly PixelRect Primary = new(0, 0, 1920, 1080);

    [Fact]
    public void Bottom_taskbar_puts_the_panel_above_it_centred_on_the_icon() =>
        Assert.Equal((new PixelRect(1298, 524, 404, 500), TaskbarEdge.Bottom),
            FlyoutPlacement.Place(new(1488, 1044, 24, 24), new(0, 0, 1920, 1032), Primary, 404, 500, 1));

    [Fact]
    public void An_icon_in_the_corner_keeps_the_panel_inside_the_screen() =>
        Assert.Equal(new PixelRect(1508, 524, 404, 500),
            FlyoutPlacement.Place(new(1890, 1044, 24, 24), new(0, 0, 1920, 1032), Primary, 404, 500, 1).Bounds);

    [Fact]
    public void Top_taskbar_puts_the_panel_below_it() =>
        Assert.Equal((new PixelRect(1298, 56, 404, 500), TaskbarEdge.Top),
            FlyoutPlacement.Place(new(1488, 12, 24, 24), new(0, 48, 1920, 1032), Primary, 404, 500, 1));

    [Fact]
    public void Left_taskbar_puts_the_panel_beside_it() =>
        Assert.Equal((new PixelRect(56, 572, 404, 500), TaskbarEdge.Left),
            FlyoutPlacement.Place(new(12, 1000, 24, 24), new(48, 0, 1872, 1080), Primary, 404, 500, 1));

    [Fact]
    public void Right_taskbar_puts_the_panel_beside_it() =>
        Assert.Equal((new PixelRect(1460, 572, 404, 500), TaskbarEdge.Right),
            FlyoutPlacement.Place(new(1884, 1000, 24, 24), new(0, 0, 1872, 1080), Primary, 404, 500, 1));

    [Fact]
    public void Another_monitor_uses_its_own_coordinates_and_scale()
    {
        // 4K at 200 %, left of and above the primary one.
        var place = FlyoutPlacement.Place(new(-600, 1008, 48, 48), new(-3840, -1080, 3840, 2064), new(-3840, -1080, 3840, 2160), 404, 500, 2);
        Assert.Equal(TaskbarEdge.Bottom, place.Edge);
        Assert.Equal((808, 1000), (place.Bounds.Width, place.Bounds.Height));
        Assert.Equal(-980, place.Bounds.X);
    }

    [Theory]
    [InlineData(1.0)]
    [InlineData(1.25)]
    [InlineData(1.5)]
    [InlineData(2.0)]
    public void The_panel_never_leaves_a_small_work_area(double scale)
    {
        var work = new PixelRect(0, 0, 1366, 720);
        var bounds = FlyoutPlacement.Place(new(1330, 730, 24, 24), work, new(0, 0, 1366, 768), 404, 900, scale).Bounds;
        Assert.InRange(bounds.X, work.X, work.X + work.Width - bounds.Width);
        Assert.InRange(bounds.Y, work.Y, work.Y + work.Height - bounds.Height);
    }

    [Fact]
    public void An_icon_in_the_overflow_opens_above_the_icon()
    {
        var place = FlyoutPlacement.Place(new(1700, 960, 24, 24), new(0, 0, 1920, 1032), Primary, 404, 500, 1);
        Assert.Equal(TaskbarEdge.Bottom, place.Edge);
        Assert.Equal(960 - 8 - 500, place.Bounds.Y);
    }

    [Theory]
    [InlineData(1700, 1050, nameof(TaskbarEdge.Bottom))]
    [InlineData(1700, 5, nameof(TaskbarEdge.Top))]
    [InlineData(5, 700, nameof(TaskbarEdge.Left))]
    [InlineData(1890, 700, nameof(TaskbarEdge.Right))]
    public void A_taskbar_that_hides_itself_leaves_no_strip_so_the_nearest_edge_counts(int x, int y, string edge) =>
        Assert.Equal(edge, FlyoutPlacement.Place(new(x, y, 24, 24), Primary, Primary, 404, 300, 1).Edge.ToString());

    // ----- Read model -----

    [Fact]
    public void The_tray_model_is_read_at_start_and_after_each_event_that_can_change_it()
    {
        var native = new FakeBeepbarNative { ModelJson = ContractTests.Fixture("tray", "Tray") };
        var ui = new FakeDispatcher();
        var host = new EngineHost(Engine.Create(native, ui, new FakeTimeProvider(), "{}", out _)!, ui, new FakeTimeProvider());
        var seen = new List<TrayIcon?>();
        host.TrayChanged += model => seen.Add(model?.Icon);
        host.ReadTray();
        native.ModelJson = ContractTests.Fixture("tray", "TraySyncing");
        native.Raise(EngineEventKind.SyncStatus, 8);
        native.Raise(EngineEventKind.Notification, 9); // changes nothing the tray shows
        ui.Pump();
        native.ModelJson = "{}";
        native.Raise(EngineEventKind.PendingChoices, 10);
        ui.Pump();
        Assert.Equal([TrayIcon.Idle, TrayIcon.Syncing, null], seen);
    }

    [Theory]
    [InlineData("Tray", true)]
    [InlineData("TraySyncing", false)]
    [InlineData("TrayCancelling", false)]
    [InlineData("TrayNoFolder", false)]
    [InlineData("TrayOffline", true)]
    public void Sync_now_is_offered_when_a_sync_can_start(string fixture, bool offered)
    {
        string folder = fixture == "TrayCancelling" ? "TraySyncing" : fixture;
        var json = JsonNode.Parse(ContractTests.Fixture("tray", folder))!.AsObject();
        if (fixture == "TrayCancelling") json["icon"] = "cancelling";
        Assert.Equal(offered, TrayState.CanSync(ContractJson.ParseReadModel<TrayModel>(json.ToJsonString())));
    }

    [Fact]
    public void Sync_now_needs_an_engine() => Assert.False(TrayState.CanSync(null));

    [Fact]
    public void Sync_now_starts_every_course()
    {
        var native = new FakeBeepbarNative();
        using var engine = Engine.Create(native, new FakeDispatcher(), TimeProvider.System, "{}", out _)!;
        Assert.Equal(Status.Ok, engine.SyncAll());
        Assert.Equal(["sync scope=0 course=0"], native.Signals);
    }
}
