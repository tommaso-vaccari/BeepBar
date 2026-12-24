using System.Runtime.InteropServices;
using BeepBar.Core.Interop;

namespace BeepBar.App;

/// <summary>An engine that never changes: it answers reads from a board's documents, accepts every command and only ever reports that it stopped.</summary>
internal sealed unsafe class FixtureNative(IReadOnlyDictionary<(int Model, long Argument), string> documents) : IBeepbarNative
{
    /// <summary>What a choice does to the documents, for a check that clicks one.</summary>
    public Func<string, int, int>? Resolve { get; init; }

    private delegate* unmanaged<nint, int, ulong, void> _observer;
    private nint _context;

    /// <summary>The engine of a board in Fixtures.json.</summary>
    public static FixtureNative Of(string board) => new(Documents(board));

    public static Dictionary<(int Model, long Argument), string> Documents(string board)
    {
        using var json = typeof(FixtureNative).Assembly.GetManifestResourceStream("BeepBar.Harness.Fixtures.json")!;
        return new ParityFixtures(json).Documents(board);
    }

    public uint AbiVersion() => AbiCheck.Expected;

    public nint EngineCreate(string configJson, out int status)
    {
        status = Status.Ok;
        return 1;
    }

    public int EngineRead(nint engine, int model, long arg, out nint json)
    {
        json = 0;
        if (!documents.TryGetValue((model, arg), out string? document)) return Status.NotFound;
        json = Marshal.StringToCoTaskMemUTF8(document);
        return Status.Ok;
    }

    public void StringFree(nint buffer) => Marshal.FreeCoTaskMem(buffer);

    public int EngineSetObserver(nint engine, delegate* unmanaged<nint, int, ulong, void> callback, nint context)
    {
        _observer = callback;
        _context = context;
        return Status.Ok;
    }

    public int EngineRequestShutdown(nint engine)
    {
        if (_observer != null) _observer(_context, EngineEventKind.ShutdownReady, 1);
        return Status.Ok;
    }

    public int AccountCompleteLogin(nint engine, string callbackUrl) => Status.Ok;
    public Func<string, int>? SetRoot { get; init; }
    public int RootSet(nint engine, string absolutePath) => SetRoot?.Invoke(absolutePath) ?? Status.Ok;
    public Func<int>? RefreshCourses { get; init; }
    public int CourseRefresh(nint engine) => RefreshCourses?.Invoke() ?? Status.Ok;
    public Func<EngineSetting, int, int>? Set { get; init; }
    public int SettingsSet(nint engine, EngineSetting setting, int value) => Set?.Invoke(setting, value) ?? Status.Ok;
    public Func<string, int>? SetSite { get; init; }
    public Func<string, int>? SetLanguage { get; set; }
    public int SettingsSetLanguage(nint engine, string language) => SetLanguage?.Invoke(language) ?? Status.Ok;
    public int SettingsSetMoodleSite(nint engine, string site) => SetSite?.Invoke(site) ?? Status.Ok;
    public int EngineNotificationsAck(nint engine, long upToId) => Status.Ok;
    public Func<int>? SignOut { get; set; }
    public int AccountSignOut(nint engine) => SignOut?.Invoke() ?? Status.Ok;
    public int EngineSyncStart(nint engine, int scope, long courseId) => Status.Ok;
    public int EngineSyncCancel(nint engine) => Status.Ok;
    public int ChoiceResolve(nint engine, string choiceId, int option) => Resolve?.Invoke(choiceId, option) ?? Status.Ok;
    public int EngineHostTick(nint engine) => Status.Ok;
    public int EngineSetNetwork(nint engine, bool reachable, bool metered) => Status.Ok;
    public int EngineSetPower(nint engine, bool lowPower) => Status.Ok;
    public int CliExecute(nint engine, string argumentsJson, delegate* unmanaged<nint, int, nint, void> callback, nint context) => Status.Unsupported;
    public void EngineDestroy(nint engine) { }
}
