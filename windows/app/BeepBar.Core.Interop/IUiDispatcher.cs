namespace BeepBar.Core.Interop;

/// <summary>Posts work to the UI thread. WinUI implements it with DispatcherQueue.TryEnqueue; tests with a queue.</summary>
public interface IUiDispatcher
{
    /// <summary>Asynchronous only: the observer must never wait for the UI thread (docs/windows-c-api.md, Callbacks).</summary>
    bool TryEnqueue(Action action);
}
