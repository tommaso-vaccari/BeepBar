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
internal sealed class NotificationDelivery(Engine engine, Func<NotificationsItemsItem, Task<bool>> show)
{
    private long _accepted;
    private bool _again;
    private bool _stopped;
    private Task _running = Task.CompletedTask;

    public static bool Concerns(int kind) => kind is EngineEventKind.Notification or EngineEventKind.RunEnded;

    /// <summary>One delivery at a time: the one that runs reads again.</summary>
    public Task DeliverAsync()
    {
        _again = true;
        return _running.IsCompleted ? _running = RunAsync() : _running;
    }

    /// <summary>Before the engine is asked to stop, which takes no acknowledgement after that. Ends with the item at hand.</summary>
    public Task StopAsync()
    {
        _stopped = true;
        return _running;
    }

    private async Task RunAsync()
    {
        while (_again && !_stopped)
        {
            // Shown before: the engine did not carry out the acknowledgement (it waits for a sync to end), or not yet.
            if (Pending().Any(item => item.Id <= _accepted)) engine.AcknowledgeNotifications(_accepted);
            while (!_stopped && Pending().FirstOrDefault(item => item.Id > _accepted) is { } next && await show(next))
            {
                // One by one: an item that the engine took away in the meantime counts as shown only by its own id.
                engine.AcknowledgeNotifications(_accepted = next.Id);
            }
        }
    }

    private NotificationsItemsItem[] Pending()
    {
        _again = false;
        try { return engine.Read<NotificationsModel>(0, out var model) == Status.Ok ? model!.Items : []; }
        catch (JsonException error) { Debug.WriteLine(error); return []; }
    }
}
