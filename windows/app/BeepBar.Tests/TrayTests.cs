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
        Assert.Equal((-980, 984 - 16 - 1000), (place.Bounds.X, place.Bounds.Y)); // the gap grows with the scale too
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

    [Fact]
    public void The_visible_taskbar_decides_the_edge_not_the_distance() => // the icon is nearer to the right edge
        Assert.Equal(TaskbarEdge.Bottom, FlyoutPlacement.Place(new(1880, 960, 24, 24), new(0, 0, 1920, 1032), Primary, 404, 500, 1).Edge);

    [Theory]
    [InlineData(nameof(TaskbarEdge.Bottom), 1508, 292)]
    [InlineData(nameof(TaskbarEdge.Right), 1508, 562)]
    public void A_taskbar_that_hides_itself_leaves_no_strip_so_Windows_says_where_it_is(string edge, int x, int y)
    {
        var place = FlyoutPlacement.Place(new(1700, 800, 24, 24), Primary, Primary, 404, 500, 1, Enum.Parse<TaskbarEdge>(edge));
        Assert.Equal((edge, x, y), (place.Edge.ToString(), place.Bounds.X, place.Bounds.Y));
    }

    // ----- Clicks on the icon -----

    [Fact]
    public void A_click_opens_and_the_next_one_closes()
    {
        var (clicks, _) = NewClicks();
        clicks.Pressed();
        Assert.True(clicks.Released());
        clicks.Shown();
        clicks.Pressed();
        clicks.Dismissed(); // the press takes the focus from the panel
        Assert.False(clicks.Released());
        clicks.Pressed();
        Assert.True(clicks.Released());
    }

    [Fact]
    public void The_focus_can_be_gone_before_the_press_arrives()
    {
        var (clicks, time) = NewClicks();
        clicks.Shown();
        clicks.Dismissed();
        time.Advance(TimeSpan.FromMilliseconds(100));
        clicks.Pressed();
        Assert.False(clicks.Released());
    }

    [Fact]
    public void A_click_after_the_panel_went_away_by_itself_opens_it()
    {
        var (clicks, time) = NewClicks();
        clicks.Shown();
        clicks.Dismissed(); // Esc, or a click elsewhere
        time.Advance(TimeSpan.FromMilliseconds(400));
        clicks.Pressed();
        Assert.True(clicks.Released());
    }

    [Fact]
    public void A_click_without_a_press_closes_the_open_panel_too()
    {
        // Not every input reports a press, and the focus can go first.
        var (clicks, _) = NewClicks();
        Assert.True(clicks.Released());
        clicks.Shown();
        clicks.Dismissed();
        Assert.False(clicks.Released());
        Assert.True(clicks.Released());
    }

    [Fact]
    public void The_keyboard_opens_and_never_closes()
    {
        // Explorer can report one Enter twice.
        var (clicks, _) = NewClicks();
        Assert.True(clicks.Key());
        clicks.Shown();
        Assert.False(clicks.Key());
        clicks.Dismissed();
        Assert.True(clicks.Key());
    }

    private static (IconClicks, FakeTimeProvider) NewClicks() { var time = new FakeTimeProvider(); return (new IconClicks(time), time); }

    // ----- Tooltip -----

    [Theory]
    [InlineData("Tray", "beepbar_up_to_date_356b5d", "BeepBar · tutto aggiornato")]
    [InlineData("TraySyncing", "TraySyncing", "BeepBar · sincronizzazione in corso, 50%")]
    [InlineData("TrayPending", "beepbar_needs_your_attention_ae9078", "BeepBar · serve una tua scelta")]
    [InlineData("TrayOffline", "beepbar_paused_or_offline_d69f55", "BeepBar · in pausa o senza connessione")]
    [InlineData("TrayIncomplete", "beepbar_sync_incomplete_retrying_on_its_own_f1c24e", "BeepBar · sincronizzazione incompleta, riprovo da solo")]
    public void The_tooltip_says_what_the_icon_shows(string fixture, string key, string text)
    {
        var json = JsonNode.Parse(ContractTests.Fixture("tray", fixture))!.AsObject();
        if (json["progress"] is not null) json["progress"] = 0.5;
        string? asked = null;
        Assert.Equal(text, TrayState.Tooltip(ContractJson.ParseReadModel<TrayModel>(json.ToJsonString()), k => { asked = k; return Italian(k); }));
        Assert.Equal(key, asked);
    }

    [Theory]
    [InlineData("syncing", "beepbar_checking_for_updates_d56fd0")]
    [InlineData("cancelling", "beepbar_stopping_the_sync_b22b00")]
    public void The_tooltip_without_a_percentage(string icon, string key)
    {
        var json = JsonNode.Parse(ContractTests.Fixture("tray", "Tray"))!.AsObject();
        json["icon"] = icon;
        Assert.Equal(Italian(key), TrayState.Tooltip(ContractJson.ParseReadModel<TrayModel>(json.ToJsonString()), Italian));
    }

    private static string Italian(string key) =>
        System.Xml.Linq.XDocument.Load(Path.Combine(AppContext.BaseDirectory, "Resources.it.resw")).Root!.Elements("data")
            .Single(data => (string?)data.Attribute("name") == key).Element("value")!.Value;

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

    [Fact]
    public void A_refused_icon_is_offered_a_few_times_by_the_clock_and_then_when_it_would_change()
    {
        int offers = 0, waits = 0;
        bool takes = false;
        var retry = new IconRetry(() => { offers++; return takes; }, () => waits++);
        retry.Try();
        retry.Shows("idle", "BeepBar", isRegistered: false); // the clock is still on it
        for (int i = 1; i < IconRetry.Tries; i++) retry.Try();
        Assert.Equal((IconRetry.Tries, IconRetry.Tries - 1), (offers, waits));

        retry.Shows("idle", "BeepBar", isRegistered: false); // nothing new
        Assert.Equal(IconRetry.Tries, offers);
        retry.Shows("offline", "BeepBar", isRegistered: false);
        Assert.Equal((IconRetry.Tries + 1, IconRetry.Tries - 1), (offers, waits)); // no more clock

        takes = true;
        retry.Shows("idle", "BeepBar", isRegistered: false);
        retry.Shows("offline", "BeepBar", isRegistered: true);
        Assert.Equal(IconRetry.Tries + 2, offers);

        retry.Lost();
        takes = false;
        retry.Try();
        Assert.Equal(IconRetry.Tries + 1, waits); // the clock starts over
    }
}
