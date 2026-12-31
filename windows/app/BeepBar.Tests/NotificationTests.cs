using System.Text.Json;
using System.Xml.Linq;
using BeepBar.App;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.Tests;

public sealed class NotificationTests
{
    private readonly FakeBeepbarNative _native = new();
    private readonly List<long> _shown = [];

    private Engine NewEngine() => Engine.Create(_native, new FakeDispatcher(), TimeProvider.System, "{}", out _)!;

    private void Publish(params long[] ids) => _native.ModelJson = JsonSerializer.Serialize(new
    {
        schemaVersion = 1, generation = 7, lastId = ids.Length == 0 ? 0 : ids.Max(),
        items = ids.Select(id => new { id, kind = "newMaterials", title = "t", body = "b", actionIds = new[] { "open" }, destination = "activity", createdAt = "2026-12-18T04:20:00Z" }),
    });

    private Task<bool> Show(NotificationsItemsItem item) { _shown.Add(item.Id); return Task.FromResult(true); }

    private int _cleared;
    private Task Clear() { _cleared++; return Task.CompletedTask; }

    private void PublishAccount(string state, long? userId = null) => _native.ModelJson = JsonSerializer.Serialize(new
    {
        schemaVersion = 1, generation = 7, state, displayName = (string?)null, isAuthenticating = false, feedback = (string?)null, userId, credentialCheck = (string?)null,
    });

    [Fact]
    public async Task What_Windows_still_shows_goes_with_its_account_and_only_then()
    {
        using var engine = NewEngine();
        var delivery = new NotificationDelivery(engine, Show, Clear);
        foreach (var (state, user, expected) in new (string, long?, int)[]
        {
            ("connected", null, 0), ("expired", null, 0), ("notConnected", null, 1), ("notConnected", null, 1),
            ("connected", 1, 2), ("connected", 1, 2), ("expired", 1, 2), ("connected", 1, 2), // the same user signs in again
            ("expired", 1, 2), ("connected", 2, 3), ("notConnected", null, 4),
        })
        {
            PublishAccount(state, user);
            await delivery.AccountChangedAsync();
            Assert.Equal(expected, _cleared);
        }
    }

    [Fact]
    public async Task A_launch_without_an_account_takes_back_what_the_last_one_left()
    {
        using var engine = NewEngine();
        PublishAccount("notConnected");
        await new NotificationDelivery(engine, Show, Clear).AccountChangedAsync();
        Assert.Equal(1, _cleared);
        PublishAccount("connected", 1);
        await new NotificationDelivery(engine, Show, Clear).AccountChangedAsync();
        Assert.Equal(1, _cleared);
    }

    [Theory]
    [InlineData(1, 0)]
    [InlineData(2, 1)]
    public async Task After_a_relaunch_only_another_account_clears_what_Windows_shows(long next, int cleared)
    {
        using var engine = NewEngine();
        var delivery = new NotificationDelivery(engine, Show, Clear);
        foreach (var (state, user) in new[] { ("connected", 1L), ("expired", 1L), ("connected", next) })
        {
            PublishAccount(state, user);
            await delivery.AccountChangedAsync();
        }
        Assert.Equal(cleared, _cleared);
    }

    [Fact]
    public async Task At_launch_nothing_is_shown_before_the_old_ones_are_taken_back()
    {
        using var engine = NewEngine();
        var clearing = new TaskCompletionSource();
        PublishAccount("notConnected");
        var starting = new NotificationDelivery(engine, Show, () => { Publish(1); return clearing.Task; }).StartAsync();
        Assert.Empty(_shown);
        clearing.SetResult();
        await starting;
        Assert.Equal([1], _shown);
    }

    [Fact]
    public async Task A_notification_on_its_way_at_the_sign_out_is_taken_back_too()
    {
        using var engine = NewEngine();
        var slow = new TaskCompletionSource<bool>();
        var delivery = new NotificationDelivery(engine, item => { _shown.Add(item.Id); return slow.Task; }, Clear);
        Publish(1);
        var delivering = delivery.DeliverAsync();
        PublishAccount("notConnected");
        var clearing = delivery.AccountChangedAsync();
        Assert.Equal(0, _cleared);
        Publish();
        slow.SetResult(true);
        await delivering;
        await clearing;
        Assert.Equal(1, _cleared);
    }

    [Fact]
    public async Task Everything_pending_behind_one_event_is_shown_in_order_and_each_is_acknowledged()
    {
        using var engine = NewEngine();
        var delivery = new NotificationDelivery(engine, Show, Clear);
        Publish(3, 5);
        await delivery.DeliverAsync();
        Publish();
        await delivery.DeliverAsync();
        Assert.Equal([3, 5], _shown);
        Assert.Equal(["ack 3", "ack 5"], _native.Signals);
    }

    [Fact]
    public async Task What_a_new_sync_takes_away_is_not_shown_and_the_item_at_hand_is_acknowledged_by_its_own_id()
    {
        using var engine = NewEngine();
        var delivery = new NotificationDelivery(engine, item => { _shown.Add(item.Id); Publish(); return Task.FromResult(true); }, Clear);
        Publish(1, 2, 3);
        await delivery.DeliverAsync();
        Assert.Equal([1], _shown);
        Assert.Equal(["ack 1"], _native.Signals);
    }

    [Fact]
    public async Task A_failed_item_stops_the_delivery_and_is_the_first_of_the_next()
    {
        using var engine = NewEngine();
        bool works = false;
        var delivery = new NotificationDelivery(engine, item => { _shown.Add(item.Id); return Task.FromResult(works || item.Id < 2); }, Clear);
        Publish(1, 2, 3);
        await delivery.DeliverAsync();
        Assert.Equal([1, 2], _shown);
        Assert.Equal(["ack 1"], _native.Signals);
        works = true;
        Publish(2, 3);
        await delivery.DeliverAsync();
        Assert.Equal([1, 2, 2, 3], _shown);
        Assert.Equal(["ack 1", "ack 2", "ack 3"], _native.Signals);
    }

    [Fact]
    public async Task Nothing_shown_means_nothing_acknowledged()
    {
        using var engine = NewEngine();
        Publish();
        await new NotificationDelivery(engine, Show, Clear).DeliverAsync();
        Publish(1);
        await new NotificationDelivery(engine, _ => Task.FromResult(false), Clear).DeliverAsync();
        _native.ReadStatus = Status.Unsupported;
        await new NotificationDelivery(engine, Show, Clear).DeliverAsync();
        Assert.Empty(_shown);
        Assert.Empty(_native.Signals);
    }

    [Fact]
    public async Task An_item_still_listed_is_acknowledged_again_and_not_shown_again()
    {
        using var engine = NewEngine();
        var delivery = new NotificationDelivery(engine, Show, Clear);
        Publish(4);
        await delivery.DeliverAsync();
        await delivery.DeliverAsync(); // OK was only "queued": during a sync the engine keeps some items
        Publish();
        await delivery.DeliverAsync();
        Assert.Equal([4], _shown);
        Assert.Equal(["ack 4", "ack 4"], _native.Signals);
    }

    [Fact]
    public async Task A_new_item_is_shown_next_to_one_that_the_engine_still_holds()
    {
        using var engine = NewEngine();
        var delivery = new NotificationDelivery(engine, Show, Clear);
        Publish(4);
        await delivery.DeliverAsync();
        Publish(4, 5);
        await delivery.DeliverAsync();
        Assert.Equal([4, 5], _shown);
        Assert.Equal(["ack 4", "ack 4", "ack 5"], _native.Signals);
    }

    [Fact]
    public async Task An_event_while_an_item_fails_tries_again_once()
    {
        using var engine = NewEngine();
        var slow = new TaskCompletionSource<bool>();
        var delivery = new NotificationDelivery(engine, item => { _shown.Add(item.Id); return _shown.Count == 1 ? slow.Task : Task.FromResult(false); }, Clear);
        Publish(1);
        var first = delivery.DeliverAsync();
        _ = delivery.DeliverAsync();
        slow.SetResult(false);
        await first;
        Assert.Equal([1, 1], _shown);
        Assert.Empty(_native.Signals);
    }

    [Fact]
    public async Task An_event_during_a_delivery_is_not_lost_and_starts_no_second_one()
    {
        using var engine = NewEngine();
        var slow = new TaskCompletionSource<bool>();
        var delivery = new NotificationDelivery(engine, item => { _shown.Add(item.Id); return item.Id == 1 ? slow.Task : Task.FromResult(true); }, Clear);
        Publish(1);
        var first = delivery.DeliverAsync();
        Publish(1, 2);
        Assert.Same(first, delivery.DeliverAsync());
        Assert.Equal([1], _shown);
        slow.SetResult(true);
        await first;
        Assert.Equal([1, 2], _shown);
        Assert.Equal(["ack 1", "ack 2"], _native.Signals);
    }

    [Fact]
    public async Task Quitting_waits_for_the_item_at_hand_acknowledges_it_and_shows_no_more()
    {
        using var engine = NewEngine();
        var slow = new TaskCompletionSource<bool>();
        var delivery = new NotificationDelivery(engine, item => { _shown.Add(item.Id); return slow.Task; }, Clear);
        Publish(1, 2);
        _ = delivery.DeliverAsync();
        var stopped = delivery.StopAsync();
        Assert.False(stopped.IsCompleted);
        slow.SetResult(true);
        await stopped;
        await delivery.DeliverAsync();
        Assert.Equal([1], _shown);
        Assert.Equal(["ack 1"], _native.Signals);
    }

    [Fact]
    public async Task What_the_next_account_gets_waits_for_the_one_before_to_be_taken_back()
    {
        using var engine = NewEngine();
        var clearing = new TaskCompletionSource();
        var delivery = new NotificationDelivery(engine, Show, () => clearing.Task);
        PublishAccount("notConnected");
        var changing = delivery.AccountChangedAsync();
        Publish(1);
        var delivering = delivery.DeliverAsync();
        Assert.Empty(_shown);
        Assert.Empty(_native.Signals);
        clearing.SetResult();
        await changing;
        await delivering;
        Assert.Equal([1], _shown);
        Assert.Equal(["ack 1"], _native.Signals);
    }

    [Fact]
    public async Task A_change_during_a_delivery_takes_back_the_item_at_hand_before_the_next_is_shown()
    {
        using var engine = NewEngine();
        var slow = new TaskCompletionSource<bool>();
        var clearing = new TaskCompletionSource();
        var clearingStarted = new TaskCompletionSource();
        List<string> order = [];
        var delivery = new NotificationDelivery(engine, item => { order.Add($"show {item.Id}"); return item.Id == 1 ? slow.Task : Task.FromResult(true); },
            () => { order.Add("clear"); clearingStarted.SetResult(); return clearing.Task; });
        Publish(1);
        var delivering = delivery.DeliverAsync();
        PublishAccount("notConnected");
        var changing = delivery.AccountChangedAsync();
        Publish(2);
        slow.SetResult(true);
        await clearingStarted.Task;
        Assert.Equal(["show 1", "clear"], order);
        clearing.SetResult();
        await changing;
        await delivering;
        Assert.Equal(["show 1", "clear", "show 2"], order);
    }

    [Fact]
    public async Task Quitting_waits_for_a_clearing()
    {
        using var engine = NewEngine();
        var clearing = new TaskCompletionSource();
        var delivery = new NotificationDelivery(engine, Show, () => clearing.Task);
        PublishAccount("notConnected");
        var changing = delivery.AccountChangedAsync();
        var stopped = delivery.StopAsync();
        Assert.False(stopped.IsCompleted);
        clearing.SetResult();
        await changing;
        await stopped;
    }

    [Fact]
    public void New_items_and_the_end_of_a_sync_start_a_delivery() =>
        Assert.Equal([EngineEventKind.Notification, EngineEventKind.RunEnded], Enumerable.Range(0, 32).Where(NotificationDelivery.Concerns).Order());

    private static NotificationsItemsItem Item(NotificationsItemsItemKind kind, NotificationsItemsItemDestination destination, string body = "b", params string[] actions) =>
        new(9, kind, "Titolo", body, actions, destination, DateTimeOffset.UnixEpoch);

    private static XElement Toast(NotificationsItemsItem item) => XElement.Parse(NotificationPayload.Xml(item, key => key));

    [Fact]
    public void The_texts_are_the_engine_s_whatever_a_file_name_holds()
    {
        var toast = Toast(Item(NotificationsItemsItemKind.ExcludedUpdates, NotificationsItemsItemDestination.Activity, "«a<b>&\"\u0001😀».pdf"));
        Assert.Equal(["Titolo", "«a<b>&\"😀».pdf"], toast.Descendants("text").Select(t => t.Value));
        Assert.Empty(toast.Descendants("action")); // the engine offered none
    }

    [Theory]
    [InlineData(NotificationsItemsItemKind.Conflicts, NotificationsItemsItemDestination.Conflicts, "Conflicts", "resolve_ef1029=Conflicts NotificationLater=dismiss")]
    [InlineData(NotificationsItemsItemKind.NewMaterials, NotificationsItemsItemDestination.Activity, "Activity", "open_50fe3c=Activity NotificationIgnore=dismiss")]
    [InlineData(NotificationsItemsItemKind.AuthenticationExpired, NotificationsItemsItemDestination.Home, "Home", "sign_in_again_3f7896=SignIn")]
    [InlineData(NotificationsItemsItemKind.NewRecordings, NotificationsItemsItemDestination.Recordings, "Recordings", "open_50fe3c=Recordings NotificationIgnore=dismiss")]
    [InlineData(NotificationsItemsItemKind.RecordingsSignInExpired, NotificationsItemsItemDestination.Recordings, "Recordings", "sign_in_again_3f7896=SignInPolimi")]
    [InlineData(NotificationsItemsItemKind.PartialSync, NotificationsItemsItemDestination.Home, "Home", "open_beepbar_769d77=Home")]
    public void A_click_opens_the_destination_and_the_buttons_say_what_they_do(object kind, object destination, string launch, string buttons)
    {
        var toast = Toast(Item((NotificationsItemsItemKind)kind, (NotificationsItemsItemDestination)destination, "b", "open", "unknown"));
        Assert.Equal(launch, (string?)toast.Attribute("launch"));
        Assert.Equal(buttons, string.Join(' ', toast.Descendants("action").Select(a => $"{(string?)a.Attribute("content")}={(string?)a.Attribute("arguments")}")));
        Assert.All(toast.Descendants("action"), a => Assert.Equal((string?)a.Attribute("arguments") == "dismiss" ? "system" : "foreground", (string?)a.Attribute("activationType")));
    }

    [Theory]
    [InlineData("Conflicts", "Conflicts")]
    [InlineData("SignIn", "SignIn")]
    [InlineData("SignInPolimi", "SignInPolimi")]
    [InlineData("", "Home")]
    [InlineData("77", "Home")]
    [InlineData("fromANewerBuild", "Home")]
    public void An_unknown_click_opens_home(string argument, string target) => Assert.Equal(target, NotificationPayload.Target(argument).ToString());

    [Fact]
    public void Only_new_files_do_not_replace_the_notification_before_them()
    {
        string Tag(NotificationsItemsItemKind kind) => NotificationPayload.Tag(Item(kind, NotificationsItemsItemDestination.Home));
        Assert.Equal(("Conflicts", "NewMaterials-9"), (Tag(NotificationsItemsItemKind.Conflicts), Tag(NotificationsItemsItemKind.NewMaterials)));
    }
}
