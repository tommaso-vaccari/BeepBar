using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>
/// Hands the engine's pending notifications to Windows, in order, and acknowledges what Windows took. The first that is
/// refused stays pending with those after it: the end of the next sync tries again. UI thread only, like the engine.
/// </summary>
/// <param name="show">True when Windows took the item. Runs elsewhere: one costs about 4 ms.</param>
internal sealed class NotificationDelivery(Engine engine, Func<NotificationsItemsItem, Task<bool>> show)
{
    private long _accepted;
    private long _acknowledged;
    private bool _running;
    private bool _again;

    public static bool Concerns(int kind) => kind is EngineEventKind.Notification or EngineEventKind.RunEnded;

    public async Task DeliverAsync()
    {
        _again = true;
        if (_running) return; // the one that runs reads again
        _running = true;
        try
        {
            while (_again)
            {
                _again = false;
                foreach (var item in Pending())
                {
                    if (item.Id <= _accepted) continue; // the engine may still list what was just acknowledged
                    if (!await show(item)) break;
                    _accepted = item.Id;
                }
                if (_accepted > _acknowledged && engine.AcknowledgeNotifications(_accepted) == Status.Ok) _acknowledged = _accepted;
            }
        }
        finally { _running = false; }
    }

    private NotificationsItemsItem[] Pending()
    {
        try { return engine.Read<NotificationsModel>(0, out var model) == Status.Ok ? model!.Items : []; }
        catch (JsonException error) { Debug.WriteLine(error); return []; }
    }
}
