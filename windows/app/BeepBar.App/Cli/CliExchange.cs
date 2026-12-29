using System.Text;

namespace BeepBar.App;

/// <summary>One connection of <see cref="CliServer"/>, over any stream so that it can be tested without a pipe.</summary>
internal static class CliExchange
{
    public static async Task ServeAsync(Stream stream, ICliEngine engine, TimeProvider time, TimeSpan requestLimit, CancellationToken stop, CancellationToken drop)
    {
        byte[]? request;
        using (var limit = new CancellationTokenSource(requestLimit, time))
        using (var both = CancellationTokenSource.CreateLinkedTokenSource(limit.Token, stop))
            request = await CliWire.ReadAsync(stream, CliWire.MaxRequest, both.Token).ConfigureAwait(false);
        if (request is null) return;

        // Continuations never run on the Core thread that answers.
        var answered = new TaskCompletionSource<CliAnswer>(TaskCreationOptions.RunContinuationsAsynchronously);
        if (!engine.Execute(Encoding.UTF8.GetString(request), (exitCode, json) => answered.TrySetResult(new(exitCode, json))))
            answered.TrySetResult(CliWire.Failure(4, "cancelled", "BeepBar si sta chiudendo.", "BeepBar is quitting."));
        var answer = await answered.Task.WaitAsync(drop).ConfigureAwait(false);

        var response = CliWire.Response(answer.ExitCode, answer.Json);
        if (response.Length > CliWire.MaxResponse)
        {
            var refused = CliWire.Failure(1, "limit_exceeded", "La risposta è troppo grande.", "The answer is too large.");
            response = CliWire.Response(refused.ExitCode, refused.Json);
        }
        await CliWire.WriteAsync(stream, response, drop).ConfigureAwait(false);
    }
}
