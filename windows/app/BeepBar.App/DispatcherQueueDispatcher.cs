using BeepBar.Core.Interop;
using Microsoft.UI.Dispatching;

namespace BeepBar.App;

/// <summary>Hands Core events to the UI thread. Asynchronous only (TryEnqueue), as the contract requires.</summary>
internal sealed class DispatcherQueueDispatcher(DispatcherQueue queue) : IUiDispatcher
{
    public bool TryEnqueue(Action action) => queue.TryEnqueue(action.Invoke);
}

