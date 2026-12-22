using System.Diagnostics;
using System.Text.Json;

namespace BeepBar.App;

/// <summary>A run that did not end by itself. <see cref="Error"/> is set only for a managed exception; a trap in the Core leaves none.</summary>
internal sealed record CrashReport(string Version, DateTimeOffset StartedAt, string? Error);

/// <summary>
/// Crash containment (#440 D12): a file that exists while BeepBar runs. Found at launch, the last run crashed.
/// Nothing is sent: the user may open a prefilled GitHub issue and reads it before posting.
/// </summary>
internal sealed class CrashMarker(string path)
{
    private const int MaxErrorLength = 1500;
    private CrashReport? _current;

    /// <summary>Marks this run and returns the report of a crashed previous one. Never throws: a launch does not depend on it.</summary>
    public CrashReport? Begin(string version, DateTimeOffset now, DateTimeOffset bootedAt)
    {
        CrashReport? previous = null;
        try
        {
            if (File.Exists(path)) previous = JsonSerializer.Deserialize<CrashReport>(File.ReadAllText(path));
        }
        catch (Exception error) when (error is JsonException || IsFileFailure(error)) { Debug.WriteLine(error); }

        Write(new CrashReport(version, now, null));
        if (previous?.Version is null) return null; // damaged
        // Windows went down after that run started: a power cut, unless the run recorded an error.
        return previous.Error is null && previous.StartedAt < bootedAt ? null : previous;
    }

    /// <summary>Adds an unhandled exception to the marker. The first one is the cause.</summary>
    public void Record(Exception error)
    {
        if (_current is not { Error: null } current) return;
        // Type and methods only. A message can hold file names, course names or a URL.
        string text = $"{error.GetType().FullName} (0x{error.HResult:X8})\n{new StackTrace(error, fNeedFileInfo: false)}";
        Write(current with { Error = text.Length > MaxErrorLength ? text[..MaxErrorLength] : text });
    }

    /// <summary>This run ended by itself: a quit, an update or the end of the Windows session.</summary>
    public void End()
    {
        _current = null;
        try { File.Delete(path); }
        catch (Exception error) when (IsFileFailure(error)) { Debug.WriteLine(error); }
    }

    public static Uri IssueUri(CrashReport report, string windowsVersion, string architecture)
    {
        string error = report.Error ?? "";
        if (error.Length > MaxErrorLength) error = error[..MaxErrorLength]; // GitHub refuses long addresses
        string body = $"""
            BeepBar {report.Version} closed unexpectedly.

            - Windows {windowsVersion}, {architecture}
            - Started: {report.StartedAt.UtcDateTime:yyyy-MM-dd HH:mm} UTC

            What were you doing when it happened?


            """ + (error.Length == 0 ? "" : $"\n```\n{error}\n```\n");
        return new Uri("https://github.com/tommaso-vaccari/BeepBar/issues/new?title="
            + Uri.EscapeDataString($"Windows: BeepBar {report.Version} closed unexpectedly") + "&body=" + Uri.EscapeDataString(body));
    }

    private void Write(CrashReport report)
    {
        _current = report;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path, JsonSerializer.Serialize(report));
        }
        catch (Exception error) when (IsFileFailure(error)) { Debug.WriteLine(error); }
    }

    private static bool IsFileFailure(Exception error) => error is IOException or UnauthorizedAccessException;
}
