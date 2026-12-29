using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>
/// Hands the engine's pending notifications to Windows, in order, and acknowledges each one that Windows took. It reads
/// again before each: a sync that starts, for example, takes away those not shown yet. The first that is refused stays
/// pending with those after it: the end of the next sync tries again. UI thread only, like the engine.
/// </summary>
/// <param name="show">True when Windows took the item. Runs elsewhere: one costs about 4 ms.</param>
/// <param name="clear">Takes back what Windows still shows.</param>
internal sealed class NotificationDelivery(Engine engine, Func<NotificationsItemsItem, Task<bool>> show, Func<Task> clear)
{
    private long _accepted;
    private bool _again;
    private bool _stopped;
    private AccountModel? _account;
    private Task _running = Task.CompletedTask;
    // Every show and every clearing, one after the other. Apart, what the next account got during a
    // clearing was acknowledged to the engine and then taken back, never to be seen.
    private Task _turn = Task.CompletedTask;

    public static bool Concerns(int kind) => kind is EngineEventKind.Notification or EngineEventKind.RunEnded;

    /// <summary>
    /// What the last launch left: first it takes back those of an account that is gone, if BeepBar ended before it could,
    /// then it shows the pending ones. Together, the first could remove what the second has just shown.
    /// </summary>
    public async Task StartAsync()
    {
        await AccountChangedAsync();
        await DeliverAsync();
    }

    /// <summary>One delivery at a time: the one that runs reads again.</summary>
    public Task DeliverAsync()
    {
        _again = true;
        return _running.IsCompleted ? _running = RunAsync() : _running;
    }

    /// <summary>
    /// After a sign-out, or when somebody else signs in over an expired account, the notification centre must not keep
    /// naming the courses and files of the one before. The engine has already dropped the pending ones, so at most the
    /// item at hand is still on its way: it goes too. The engine names the user also after a relaunch, so the same one
    /// signing in again takes nothing away (#909).
    /// The clearing takes the next turn, so whatever is shown after it is the new account's.
    /// </summary>
    public Task AccountChangedAsync()
    {
        AccountModel? account;
        try { if (engine.Read(0, out account) != Status.Ok) return Task.CompletedTask; }
        catch (JsonException error) { Debug.WriteLine(error); return Task.CompletedTask; }
        var before = _account;
        _account = account;
        bool isGone = account!.State == AccountState.NotConnected && before?.State != AccountState.NotConnected;
        if (!isGone && (before is null || account.UserId is null || account.UserId == before.UserId)) return Task.CompletedTask;
        return InTurnAsync(clear);
    }

    /// <summary>
    /// Before the engine is asked to stop, which takes no acknowledgement after that. Ends with the item at hand and the
    /// clearings asked for. The quit does not wait for ever, should Windows never answer.
    /// </summary>
    public Task StopAsync()
    {
        _stopped = true;
        return _turn;
    }

    private Task InTurnAsync(Func<Task> work)
    {
        var before = _turn;
        return _turn = Run();

        async Task Run()
        {
            // On the UI thread again, where the engine lives. A turn that failed does not stop the ones after it.
            await before.ConfigureAwait(ConfigureAwaitOptions.ContinueOnCapturedContext | ConfigureAwaitOptions.SuppressThrowing);
            await work();
        }
    }

    private async Task RunAsync()
    {
        while (_again && !_stopped)
        {
            // Shown before: the engine did not carry out the acknowledgement (it waits for a sync to end), or not yet.
            await InTurnAsync(() =>
            {
                if (!_stopped && Pending().Any(item => item.Id <= _accepted)) engine.AcknowledgeNotifications(_accepted);
                return Task.CompletedTask;
            });
            while (await ShowNextAsync()) { }
        }
    }

    /// <summary>One turn: what is pending is read in it, after any clearing before it. False when nothing more can be shown.</summary>
    private async Task<bool> ShowNextAsync()
    {
        bool shown = false;
        await InTurnAsync(async () =>
        {
            if (_stopped || Pending().FirstOrDefault(item => item.Id > _accepted) is not { } next || !await show(next)) return;
            // One by one: an item that the engine took away in the meantime counts as shown only by its own id.
            engine.AcknowledgeNotifications(_accepted = next.Id);
            shown = true;
        });
        return shown;
    }

    private NotificationsItemsItem[] Pending()
    {
        _again = false;
        try { return engine.Read<NotificationsModel>(0, out var model) == Status.Ok ? model!.Items : []; }
        catch (JsonException error) { Debug.WriteLine(error); return []; }
    }
}
