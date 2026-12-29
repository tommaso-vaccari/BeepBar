using System.Text;
using System.Text.Json;

namespace BeepBar.App;

/// <summary>What <see cref="CliClient"/> needs from Windows.</summary>
internal interface ICliPlatform
{
    bool IsAppRunning();
    /// <summary>The saved "Allow agents" choice, read without the engine. False when it cannot be read.</summary>
    bool IsAgentAccessSaved();
    /// <summary>Starts the BeepBar.exe of this install, with no window. False when there is none or Windows refuses.</summary>
    bool StartApp();
    /// <summary>A connection to the pipe, or null when none opens in <paramref name="wait"/>.</summary>
    Task<Stream?> ConnectAsync(TimeSpan wait, CancellationToken cancel);
    /// <summary>Whether the process at the other end runs as this user.</summary>
    bool IsServerTrusted(Stream connection);
}

/// <summary>One command of <c>beepbar-cli.exe</c>: find BeepBar, hand it the arguments, return its answer.</summary>
internal static class CliClient
{
    /// <summary>For a BeepBar that is starting, or busy with sixteen other clients.</summary>
    internal static readonly TimeSpan ConnectLimit = TimeSpan.FromSeconds(15);

    public static async Task<CliAnswer> RunAsync(ICliPlatform platform, IReadOnlyList<string> arguments, CancellationToken cancel = default)
    {
        // Windows lets an argument hold half of a surrogate pair, which JSON cannot carry.
        if (!arguments.All(IsText))
            return CliWire.Failure(2, "invalid_arguments", "Comando o argomenti non validi.", "Invalid command or arguments.");
        var request = CliWire.Request(arguments);
        if (request.Length > CliWire.MaxRequest)
            return CliWire.Failure(2, "limit_exceeded", "Troppi argomenti.", "Too many arguments.");
        if (!platform.IsAppRunning())
        {
            // Checked before starting, so a refused command leaves nothing running.
            if (!platform.IsAgentAccessSaved())
                return CliWire.Failure(1, "agent_access_disabled",
                    "L’accesso degli agenti è disattivato nelle impostazioni di BeepBar.", "Agent access is turned off in BeepBar's settings.");
            if (!platform.StartApp()) return NotRunning();
        }
        await using var connection = await platform.ConnectAsync(ConnectLimit, cancel).ConfigureAwait(false);
        if (connection is null) return NotRunning();
        if (!platform.IsServerTrusted(connection))
            return CliWire.Failure(1, "server_untrusted",
                "Il canale di BeepBar è tenuto da un altro utente: non è stato inviato nulla.", "BeepBar's channel is held by another user: nothing was sent.");

        // From the first byte sent BeepBar may have acted: a lost link is never reported as a failure to retry.
        try
        {
            await CliWire.WriteAsync(connection, request, cancel).ConfigureAwait(false);
            if (await CliWire.ReadAsync(connection, CliWire.MaxResponse, cancel).ConfigureAwait(false) is { } payload
                && CliWire.ParseResponse(payload) is { } answer) return answer;
        }
        catch (IOException) { }
        return CliWire.Failure(1, "outcome_unknown",
            "Collegamento con BeepBar perso dopo l’invio: l’esito non è noto. Controlla in BeepBar prima di ripetere il comando.",
            "The link to BeepBar was lost after sending: the outcome is unknown. Check in BeepBar before running the command again.");
    }

    internal static bool IsText(string argument)
    {
        try { _ = Strict.GetByteCount(argument); return true; }
        catch (EncoderFallbackException) { return false; }
    }

    private static readonly UTF8Encoding Strict = new(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true);

    private static CliAnswer NotRunning() => CliWire.Failure(1, "app_not_running",
        "BeepBar non è in esecuzione e non è stato possibile avviarlo. Aprilo e riprova.", "BeepBar isn't running and couldn't be started. Open it and try again.");

    /// <summary>The engine's setting as <c>settings.json</c> holds it, for the one case where no engine runs.</summary>
    public static bool ReadsAgentAccess(string dataFolder)
    {
        try
        {
            using var settings = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(dataFolder, "settings.json")));
            return settings.RootElement.TryGetProperty("io.github.tvaccari.beepbar.agent-access.v1", out var value) && value.ValueKind == JsonValueKind.True;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException) { return false; }
    }
}
