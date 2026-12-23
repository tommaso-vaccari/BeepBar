using BeepBar.Core.Interop;

namespace BeepBar.App;

/// <summary>
/// <see cref="ICliEngine"/> over the live engine. The pipe asks from its own threads, and the Core wants its calls
/// serialized, so each command is handed to the UI thread, which makes every other call.
/// </summary>
internal sealed class CliEngine(Engine engine, IUiDispatcher ui) : ICliEngine
{
    public bool Execute(string argumentsJson, Action<int, string> completion) => ui.TryEnqueue(() =>
    {
        if (engine.ExecuteCli(argumentsJson, completion) == Status.Ok) return;
        var closing = CliWire.Failure(4, "cancelled", "BeepBar si sta chiudendo.", "BeepBar is quitting.");
        completion(closing.ExitCode, closing.Json);
    });
}
