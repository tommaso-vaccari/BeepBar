using System.Text.Json.Nodes;
using BeepBar.App;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;
using Microsoft.Extensions.Time.Testing;

namespace BeepBar.Tests;

public sealed class TrayTests
{
    // ----- Icon -----

    private static readonly DateTimeOffset Noon = new(2026, 12, 28, 12, 0, 0, TimeSpan.Zero);

    [Theory]
    [InlineData(16)]
    [InlineData(20)]
    [InlineData(24)]
    [InlineData(32)]
    [InlineData(48)]
    public void The_cap_is_as_wide_as_the_icon_and_level_in_it(int size)
    {
        var (left, top, right, bottom) = Ink(TrayIconDrawing.Draw(new(TrayIcon.Idle), size), size);
        Assert.Equal((0, size - 1), (left, right));
        Assert.InRange(Math.Abs(top - (size - 1 - bottom)), 0, 1);
        Assert.InRange(bottom - top + 1, size * 0.68, size * 0.85);
    }

    [Fact]
    public void Each_state_looks_different()
    {
        TrayIconFrame[] frames = [new(TrayIcon.Idle), new(TrayIcon.Syncing, 0.04), new(TrayIcon.Syncing, 0.5), new(TrayIcon.Cancelling), new(TrayIcon.NeedsYou), new(TrayIcon.Retrying), new(TrayIcon.Dimmed)];
        Assert.Equal(frames.Length, frames.Select(frame => Convert.ToHexString(TrayIconDrawing.Draw(frame, 16))).Distinct().Count());
        Assert.Equal(TrayIconDrawing.Draw(new(TrayIcon.Idle), 16), TrayIconDrawing.Draw(new(TrayIcon.Syncing, 1), 16)); // a full cap is the cap
        Assert.InRange(TrayIconDrawing.Draw(new(TrayIcon.Dimmed), 32).Max(), 100, 104);
    }

    [Theory]
    [InlineData(TrayIcon.NeedsYou, 16)]
    [InlineData(TrayIcon.Retrying, 16)]
    [InlineData(TrayIcon.NeedsYou, 32)]
    [InlineData(TrayIcon.Retrying, 32)]
    public void The_badge_does_not_touch_the_cap(TrayIcon icon, int size)
    {
        var pixels = TrayIconDrawing.Draw(new(icon), size);
        var seen = new HashSet<int>();
        int parts = 0;
        for (int first = 0; first < pixels.Length; first++)
        {
            if (pixels[first] < 64 || !seen.Add(first)) continue;
            parts++;
            var next = new Stack<int>([first]);
            while (next.TryPop(out int at))
                for (int dy = -1; dy <= 1; dy++)
                    for (int dx = -1; dx <= 1; dx++)
                        if (at % size + dx is var x && at / size + dy is var y && x >= 0 && x < size && y >= 0 && y < size && pixels[y * size + x] >= 64 && seen.Add(y * size + x)) next.Push(y * size + x);
        }
        Assert.Equal(2, parts);
    }

    [Theory]
    [InlineData(false, 0xff)]
    [InlineData(true, 0x1a)]
    public void The_icon_is_white_on_a_dark_taskbar_and_dark_on_a_light_one(bool light, byte ink)
    {
        var resource = TrayIconDrawing.Resource(new(TrayIcon.Idle), 20, light);
        Assert.Equal(40 + 20 * 20 * 4 + 4 * 20, resource.Length);
        Assert.Equal((40, 20, 40, 1, 32), (BitConverter.ToInt32(resource, 0), BitConverter.ToInt32(resource, 4), BitConverter.ToInt32(resource, 8), BitConverter.ToInt16(resource, 12), BitConverter.ToInt16(resource, 14)));
        var pixels = TrayIconDrawing.Draw(new(TrayIcon.Idle), 20);
        for (int i = 0; i < pixels.Length; i++)
            Assert.Equal([ink, ink, ink, pixels[i]], resource[(40 + ((19 - i / 20) * 20 + i % 20) * 4)..][..4]);
    }

    [Fact]
    public void A_sync_fills_the_cap_and_a_new_one_that_succeeds_makes_it_jump()
    {
        var time = new FakeTimeProvider();
        var motion = new TrayIconMotion(time);
        motion.Show(TrayIcon.Idle, null, Noon, true);
        Assert.False(motion.IsMoving); // the last sync of another day is no news
        motion.Show(TrayIcon.Syncing, null, null, true);
        Assert.Equal(new(TrayIcon.Syncing, 0), motion.Frame);
        Run(motion, time);
        Assert.Equal(new(TrayIcon.Syncing, 0.04), motion.Frame);
        motion.Show(TrayIcon.Syncing, 0.5, null, true);
        var fills = Run(motion, time).Select(frame => frame.Fill).ToList();
        Assert.Equal(fills.Order(), fills);
        Assert.Equal(new(TrayIcon.Syncing, 0.5), motion.Frame);

        motion.Show(TrayIcon.Idle, null, Noon.AddHours(1), true);
        var end = Run(motion, time);
        Assert.Contains(end, frame => frame is { Icon: TrayIcon.Syncing, Fill: > 0.9 });
        Assert.InRange(end.Min(frame => frame.Scale), 0.78, 0.83);
        Assert.Equal(new(TrayIcon.Idle), motion.Frame);
    }

    [Fact]
    public void A_sync_that_ends_without_success_does_not_jump()
    {
        var time = new FakeTimeProvider();
        var motion = new TrayIconMotion(time);
        motion.Show(TrayIcon.Idle, null, Noon, true);
        motion.Show(TrayIcon.Syncing, 0.5, null, true);
        Run(motion, time);
        motion.Show(TrayIcon.Idle, null, Noon, true); // the earlier one again
        Assert.False(motion.IsMoving);
        Assert.Equal(new(TrayIcon.Idle), motion.Frame);
    }

    [Fact]
    public void A_stopped_sync_empties_the_cap_even_when_the_engine_is_ready_first()
    {
        var time = new FakeTimeProvider();
        var motion = new TrayIconMotion(time);
        motion.Show(TrayIcon.Syncing, 0.8, null, true);
        Run(motion, time);
        motion.Show(TrayIcon.Cancelling, null, null, true);
        time.Advance(TimeSpan.FromMilliseconds(33));
        motion.Step();
        motion.Show(TrayIcon.Idle, null, Noon, true);
        Assert.True(motion.IsMoving);
        var frames = Run(motion, time);
        Assert.All(frames.SkipLast(1), frame => Assert.Equal(TrayIcon.Cancelling, frame.Icon));
        Assert.All(frames, frame => Assert.Equal(1, frame.Scale));
        Assert.Equal(new(TrayIcon.Idle), motion.Frame);
    }

    [Fact]
    public void A_problem_shows_at_once_and_so_does_everything_without_animations()
    {
        var time = new FakeTimeProvider();
        var motion = new TrayIconMotion(time);
        motion.Show(TrayIcon.Syncing, 0.8, null, true);
        motion.Show(TrayIcon.NeedsYou, null, null, true);
        Assert.Equal((new(TrayIcon.NeedsYou), false), (motion.Frame, motion.IsMoving));
        motion.Show(TrayIcon.Syncing, 0.8, null, false);
        Assert.Equal((new(TrayIcon.Syncing, 0.8), false), (motion.Frame, motion.IsMoving));
        motion.Show(TrayIcon.Idle, null, Noon, false);
        Assert.Equal((new(TrayIcon.Idle), false), (motion.Frame, motion.IsMoving));
    }

    private static List<TrayIconFrame> Run(TrayIconMotion motion, FakeTimeProvider time)
    {
        var frames = new List<TrayIconFrame>();
        while (motion.IsMoving)
        {
            Assert.True(frames.Count < 100, "it never ends");
            time.Advance(TimeSpan.FromMilliseconds(33));
            motion.Step();
            frames.Add(motion.Frame);
        }
        return frames;
    }

    private static (int Left, int Top, int Right, int Bottom) Ink(byte[] pixels, int size)
    {
        var seen = Enumerable.Range(0, pixels.Length).Where(i => pixels[i] > 40).ToList();
        return (seen.Min(i => i % size), seen.Min(i => i / size), seen.Max(i => i % size), seen.Max(i => i / size));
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
            FlyoutPlacement.Place(new(1488, 12, 24, 24), new(0, 48, 1920, 1032), Primary, 404, 500, 1, TaskbarEdge.Top));

    [Fact]
    public void Left_taskbar_puts_the_panel_beside_it() =>
        Assert.Equal((new PixelRect(56, 572, 404, 500), TaskbarEdge.Left),
            FlyoutPlacement.Place(new(12, 1000, 24, 24), new(48, 0, 1872, 1080), Primary, 404, 500, 1, TaskbarEdge.Left));

    [Fact]
    public void Right_taskbar_puts_the_panel_beside_it() =>
        Assert.Equal((new PixelRect(1460, 572, 404, 500), TaskbarEdge.Right),
            FlyoutPlacement.Place(new(1884, 1000, 24, 24), new(0, 0, 1872, 1080), Primary, 404, 500, 1, TaskbarEdge.Right));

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
    public void An_icon_in_the_overflow_puts_the_panel_on_the_taskbar() // the overflow closes, and nothing would be under the panel
    {
        var place = FlyoutPlacement.Place(new(1700, 960, 24, 24), new(0, 0, 1920, 1032), Primary, 404, 500, 1);
        Assert.Equal(TaskbarEdge.Bottom, place.Edge);
        Assert.Equal(1032 - 8 - 500, place.Bounds.Y);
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

    [Fact]
    public void A_bar_of_another_app_does_not_pass_for_the_taskbar() // docked on top, while the taskbar hides itself at the bottom
    {
        var place = FlyoutPlacement.Place(new(1488, 1044, 24, 24), new(0, 32, 1920, 1048), Primary, 404, 500, 1);
        Assert.Equal((new PixelRect(1298, 1044 - 8 - 500, 404, 500), TaskbarEdge.Bottom), place);
    }

    [Theory]
    [InlineData(1700, 960, 0, 1032, true)] // over the taskbar
    [InlineData(1488, 1044, 0, 1032, false)] // on it
    [InlineData(1488, 1044, 0, 1080, false)] // on one that hides itself
    [InlineData(1488, 1044, 32, 1048, false)] // the same, with a bar of another app on top
    public void An_icon_behind_the_arrow_is_told_from_one_on_the_taskbar(int x, int y, int workY, int workHeight, bool isHidden) =>
        Assert.Equal(isHidden, FlyoutPlacement.IsInOverflow(new(x, y, 24, 24), new(0, workY, 1920, workHeight), Primary, TaskbarEdge.Bottom));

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
