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
    /// <summary>A report nobody has seen yet: a run restarted in the background may end without ever opening a window.</summary>
    private readonly string _pending = Path.Combine(Path.GetDirectoryName(path)!, "crash.json");
    private const int MaxErrorLength = 1500;
    private CrashReport? _current;

    /// <summary>Marks this run and returns the report of a crashed earlier one until <see cref="Offered"/>. Never throws: a launch does not depend on it.</summary>
    public CrashReport? Begin(string version, DateTimeOffset now, DateTimeOffset bootedAt)
    {
        var previous = Read(path);
        // Windows went down after that run started: a power cut, unless the run recorded an error.
        if (previous is { Error: null } && previous.StartedAt < bootedAt) previous = null;
        if (previous is not null) Save(_pending, previous);
        _current = new CrashReport(version, now, null);
        Save(path, _current);
        return previous ?? Read(_pending);
    }

    /// <summary>The user has seen the report.</summary>
    public void Offered() => Delete(_pending);

    /// <summary>Adds an unhandled exception to the marker. The first one is the cause.</summary>
    public void Record(Exception error)
    {
        if (_current is not { Error: null } current) return;
        // Type and methods only. A message can hold file names, course names or a URL.
        string text = $"{error.GetType().FullName} (0x{error.HResult:X8})\n{new StackTrace(error, fNeedFileInfo: false)}";
        _current = current with { Error = text.Length > MaxErrorLength ? text[..MaxErrorLength] : text };
        Save(path, _current);
    }

    /// <summary>This run ended by itself: a quit, an update or the end of the Windows session.</summary>
    public void End()
    {
        _current = null;
        Delete(path);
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

    private static CrashReport? Read(string file)
    {
        try
        {
            if (File.Exists(file) && JsonSerializer.Deserialize<CrashReport>(File.ReadAllText(file)) is { Version: not null } report) return report;
        }
        catch (Exception error) when (error is JsonException || IsFileFailure(error)) { Debug.WriteLine(error); }
        return null;
    }

    private static void Delete(string file)
    {
        try { File.Delete(file); }
        catch (Exception error) when (IsFileFailure(error)) { Debug.WriteLine(error); }
    }

    private static void Save(string file, CrashReport report)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            File.WriteAllText(file, JsonSerializer.Serialize(report));
        }
        catch (Exception error) when (IsFileFailure(error)) { Debug.WriteLine(error); }
    }

    private static bool IsFileFailure(Exception error) => error is IOException or UnauthorizedAccessException;
}
