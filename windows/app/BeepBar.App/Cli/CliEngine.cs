using System.Runtime.CompilerServices;
using BeepBar.Core.Interop;

namespace BeepBar.App;

/// <summary>
/// <see cref="ICliEngine"/> over the live engine. The pipe asks from its own threads, and the Core wants its calls
/// serialized, so each command is handed to the UI thread, which makes every other call.
/// </summary>
internal sealed class CliEngine(Engine engine, IUiDispatcher ui) : ICliEngine
{
    /// <summary>The commands that the UI thread has not taken yet.</summary>
    private readonly HashSet<StrongBox<Action<int, string>>> _waiting = [];
    private bool _isClosed;
    private int _running;

    /// <summary>A command is not answered yet, such as a download for an agent: BeepBar is in use (#865).</summary>
    public bool IsBusy => Volatile.Read(ref _running) > 0;

    public bool Execute(string argumentsJson, Action<int, string> answer)
    {
        Action<int, string> completion = (exitCode, json) =>
        {
            Interlocked.Decrement(ref _running); // before the answer: whoever has it finds BeepBar free
            answer(exitCode, json);
        };
        var command = new StrongBox<Action<int, string>>(completion);
        lock (_waiting)
        {
            if (_isClosed) return false;
            _waiting.Add(command);
            Interlocked.Increment(ref _running);
        }
        if (ui.TryEnqueue(() =>
        {
            if (Take(command) && engine.ExecuteCli(argumentsJson, completion) != Status.Ok) Cancel(completion);
        })) return true;
        if (!Take(command)) return true; // answered by Close in the meantime
        Interlocked.Decrement(ref _running);
        return false;
    }

    /// <summary>
    /// For the end of the Windows session, which holds the UI thread until the process goes: what still waits for that
    /// thread is answered now, and nothing more is taken.
    /// </summary>
    public void Close()
    {
        StrongBox<Action<int, string>>[] left;
        lock (_waiting)
        {
            _isClosed = true;
            left = [.. _waiting];
            _waiting.Clear();
        }
        foreach (var command in left) Cancel(command.Value!);
    }

    private bool Take(StrongBox<Action<int, string>> command)
    {
        lock (_waiting) return _waiting.Remove(command);
    }

    private static void Cancel(Action<int, string> completion)
    {
        var closing = CliWire.Failure(4, "cancelled", "BeepBar si sta chiudendo.", "BeepBar is quitting.");
        completion(closing.ExitCode, closing.Json);
    }
}
