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

    /// <summary>The catalogue is the same on every board.</summary>
    private static readonly Lazy<string> s_sites = new(() =>
    {
        using var sites = new StreamReader(typeof(FixtureNative).Assembly.GetManifestResourceStream("BeepBar.Harness.Sites.json")!);
        return sites.ReadToEnd();
    });

    /// <summary>No tick has ended yet: without TICKS a page refuses every click.</summary>
    public const string NoTicks = """{"schemaVersion":1,"generation":1,"since":0,"last":0,"lessons":[]}""";

    public int EngineRead(nint engine, int model, long arg, out nint json)
    {
        json = 0;
        if (!documents.TryGetValue((model, arg), out string? document) && (document = model switch { Model.Sites => s_sites.Value, Model.Ticks => NoTicks, _ => null }) is null) return Status.NotFound;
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

    private delegate* unmanaged<nint, int, ulong, nint, void> _page;
    public Action<PageEvent, ulong, ulong, string?, bool>? PageReported { get; init; }
    public Action<ulong, string?>? PageAnswered { get; init; }
    public Func<PageQuestion, string?, int, bool>? PageAsked { get; init; }
    public int HostSetPage(nint engine, delegate* unmanaged<nint, int, ulong, nint, void> callback, nint context) { _page = callback; return Status.Ok; }
    public int HostPageEvent(nint engine, int what, ulong command, ulong navigation, string? url, bool isLoading) { PageReported?.Invoke((PageEvent)what, command, navigation, url, isLoading); return Status.Ok; }
    public int HostPageAnswer(nint engine, ulong request, string? text, string? url, bool isLoading) { PageAnswered?.Invoke(request, text); return Status.Ok; }
    public int HostPageDecide(nint engine, int question, ulong command, string? url, int value) => PageAsked?.Invoke((PageQuestion)question, url, value) == true ? 1 : 0;
    public int HostSetEnrolment(nint engine, delegate* unmanaged<nint, nint, void> changed, delegate* unmanaged<nint, nint, int> openPage, nint context) => Status.Ok;
    public int EnrolmentAnswer(nint engine, string id, bool confirmed, nint key) => Folders?.Invoke(nameof(EnrolmentAnswer), [id, confirmed, Marshal.PtrToStringUTF8(key)]) ?? Status.Ok;
    /// <summary>The engine tells the browser of the recordings what to do.</summary>
    public void Page(PageCommand command, ulong number, string? text = null)
    {
        nint copy = Marshal.StringToCoTaskMemUTF8(text);
        _page(_context, (int)command, number, copy);
        Marshal.FreeCoTaskMem(copy);
    }

    public int AccountCompleteLogin(nint engine, string callbackUrl, string? cookiesJson) => Status.Ok;
    public Func<string, int>? SetRoot { get; init; }
    public int RootSet(nint engine, string absolutePath) => SetRoot?.Invoke(absolutePath) ?? Status.Ok;
    public Func<int>? RefreshCourses { get; init; }
    public int CourseRefresh(nint engine) => RefreshCourses?.Invoke() ?? Status.Ok;
    public Func<EngineSetting, int, int>? Set { get; init; }
    public int SettingsSet(nint engine, EngineSetting setting, int value) => Set?.Invoke(setting, value) ?? Status.Ok;
    public Func<string, int>? SetSite { get; set; }
    public Func<string, int>? SetLanguage { get; set; }
    public int SettingsSetAgentDownloads(nint engine, string? path) => Folders?.Invoke(nameof(SettingsSetAgentDownloads), [path]) ?? Status.Ok;
    public int SettingsSetLanguage(nint engine, string language) => SetLanguage?.Invoke(language) ?? Status.Ok;
    public int SettingsSetMoodleSite(nint engine, string site) => SetSite?.Invoke(site) ?? Status.Ok;
    public int EngineNotificationsAck(nint engine, long upToId) => Status.Ok;
    public Func<int>? SignOut { get; set; }
    public int AccountSignOut(nint engine) => SignOut?.Invoke() ?? Status.Ok;
    public Func<int>? Verify { get; set; }
    public int AccountVerify(nint engine) => Verify?.Invoke() ?? Status.Ok;
    public int EngineSyncStart(nint engine, int scope, long courseId) => Folders?.Invoke(nameof(EngineSyncStart), [scope, courseId]) ?? Status.Ok;
    public int EngineSyncCancel(nint engine) => Status.Ok;
    public int ChoiceResolve(nint engine, string choiceId, int option) => Resolve?.Invoke(choiceId, option) ?? Status.Ok;
    public int RecoveryRetry(nint engine) => Folders?.Invoke(nameof(RecoveryRetry), []) ?? Status.Ok;
    public int RecoveryAbandonMoves(nint engine) => Folders?.Invoke(nameof(RecoveryAbandonMoves), []) ?? Status.Ok;
    public int RootConfirm(nint engine, long confirmationId) => Folders?.Invoke(nameof(RootConfirm), [confirmationId]) ?? Status.Ok;
    /// <summary>What the commands of a course, its folders and its files do, by name and arguments; Ok when null.</summary>
    public Func<string, object?[], int>? Folders { get; set; }
    public int OrganizeOpen(nint engine, long courseId, bool restore) => Folders?.Invoke(nameof(OrganizeOpen), [courseId, restore]) ?? Status.Ok;
    public int OrganizePreview(nint engine, int layout, bool moveEditedFiles) => Folders?.Invoke(nameof(OrganizePreview), [layout, moveEditedFiles]) ?? Status.Ok;
    public int OrganizeBack(nint engine) => Folders?.Invoke(nameof(OrganizeBack), []) ?? Status.Ok;
    public int OrganizeApply(nint engine, long planId) => Folders?.Invoke(nameof(OrganizeApply), [planId]) ?? Status.Ok;
    public int OrganizeClose(nint engine) => Folders?.Invoke(nameof(OrganizeClose), []) ?? Status.Ok;
    public int ModuleFoldersOpen(nint engine, long courseId) => Folders?.Invoke(nameof(ModuleFoldersOpen), [courseId]) ?? Status.Ok;
    public int ModuleFoldersPreview(nint engine, long moduleId, string? folder) => Folders?.Invoke(nameof(ModuleFoldersPreview), [moduleId, folder]) ?? Status.Ok;
    public int ModuleFoldersApply(nint engine, string planId) => Folders?.Invoke(nameof(ModuleFoldersApply), [planId]) ?? Status.Ok;
    public int ModuleFoldersDeleteRule(nint engine, long moduleId) => Folders?.Invoke(nameof(ModuleFoldersDeleteRule), [moduleId]) ?? Status.Ok;
    public int ModuleFoldersClose(nint engine) => Folders?.Invoke(nameof(ModuleFoldersClose), []) ?? Status.Ok;
    public int CourseSetEnabled(nint engine, long courseId, bool enabled) => Folders?.Invoke(nameof(CourseSetEnabled), [courseId, enabled]) ?? Status.Ok;
    public int CourseRenameFolder(nint engine, long courseId, string name) => Folders?.Invoke(nameof(CourseRenameFolder), [courseId, name]) ?? Status.Ok;
    public int CourseSetColor(nint engine, long courseId, int hue) => Folders?.Invoke(nameof(CourseSetColor), [courseId, hue]) ?? Status.Ok;
    public int CourseResetColors(nint engine) => Folders?.Invoke(nameof(CourseResetColors), []) ?? Status.Ok;
    public int RecordingsSetEnabled(nint engine, bool enabled) => Folders?.Invoke(nameof(RecordingsSetEnabled), [enabled]) ?? Status.Ok;
    public int RecordingsSignIn(nint engine) => Folders?.Invoke(nameof(RecordingsSignIn), []) ?? Status.Ok;
    public int RecordingsShowAccount(nint engine) => Folders?.Invoke(nameof(RecordingsShowAccount), []) ?? Status.Ok;
    public int RecordingsSetEmail(nint engine, string? email) => Folders?.Invoke(nameof(RecordingsSetEmail), [email]) ?? Status.Ok;
    public int RecordingsForgetStudyData(nint engine) => Folders?.Invoke(nameof(RecordingsForgetStudyData), []) ?? Status.Ok;
    public int RecordingsRetryStudyDeletion(nint engine) => Folders?.Invoke(nameof(RecordingsRetryStudyDeletion), []) ?? Status.Ok;
    public int RecordingsRetrySessionDeletion(nint engine) => Folders?.Invoke(nameof(RecordingsRetrySessionDeletion), []) ?? Status.Ok;
    public int RecordingsRefresh(nint engine, long courseId, bool force) => Folders?.Invoke(nameof(RecordingsRefresh), [courseId, force]) ?? Status.Ok;
    public int RecordingsMarkSeen(nint engine, long courseId) => Folders?.Invoke(nameof(RecordingsMarkSeen), [courseId]) ?? Status.Ok;
    public int RecordingsSetDone(nint engine, string lessonId, bool done, bool leavesWatchlist) => Folders?.Invoke(nameof(RecordingsSetDone), [lessonId, done, leavesWatchlist]) ?? Status.Ok;
    public int RecordingsUndoDone(nint engine, string lessonId) => Folders?.Invoke(nameof(RecordingsUndoDone), [lessonId]) ?? Status.Ok;
    public int NewsMarkSeen(nint engine, long courseId) => Folders?.Invoke(nameof(NewsMarkSeen), [courseId]) ?? Status.Ok;
    public int TimerStart(nint engine, TimerMode mode, int minutes) => Folders?.Invoke(nameof(TimerStart), [mode, minutes]) ?? Status.Ok;
    public int TimerReplace(nint engine, TimerMode mode, int minutes) => Folders?.Invoke(nameof(TimerReplace), [mode, minutes]) ?? Status.Ok;
    public int TimerPause(nint engine) => Folders?.Invoke(nameof(TimerPause), []) ?? Status.Ok;
    public int TimerResume(nint engine) => Folders?.Invoke(nameof(TimerResume), []) ?? Status.Ok;
    public int TimerSkip(nint engine) => Folders?.Invoke(nameof(TimerSkip), []) ?? Status.Ok;
    public int TimerStop(nint engine) => Folders?.Invoke(nameof(TimerStop), []) ?? Status.Ok;
    public int TimerRefresh(nint engine) => Folders?.Invoke(nameof(TimerRefresh), []) ?? Status.Ok;
    public int TimerSetPomodoro(nint engine, int studyMinutes, int shortBreakMinutes, int longBreakMinutes, int longBreakEvery) =>
        Folders?.Invoke(nameof(TimerSetPomodoro), [studyMinutes, shortBreakMinutes, longBreakMinutes, longBreakEvery]) ?? Status.Ok;
    public int RecordingsSetAllDone(nint engine, long courseId, bool done) => Folders?.Invoke(nameof(RecordingsSetAllDone), [courseId, done]) ?? Status.Ok;
    public int RecordingsSetWatchlisted(nint engine, string lessonId, long courseId, bool on) => Folders?.Invoke(nameof(RecordingsSetWatchlisted), [lessonId, courseId, on]) ?? Status.Ok;
    public int RecordingsAddLesson(nint engine, string link, string title, long courseId) => Folders?.Invoke(nameof(RecordingsAddLesson), [link, title, courseId]) ?? Status.Ok;
    public int RecordingsDeleteLesson(nint engine, string lessonId) => Folders?.Invoke(nameof(RecordingsDeleteLesson), [lessonId]) ?? Status.Ok;
    public int RecordingsFindLink(nint engine, string lessonId) => Folders?.Invoke(nameof(RecordingsFindLink), [lessonId]) ?? Status.Ok;
    public int PlaybackOpen(nint engine, string lessonId, long courseId) => Folders?.Invoke(nameof(PlaybackOpen), [lessonId, courseId]) ?? Status.Ok;
    public int PlaybackReport(nint engine, long streamId, int kind, double position, double duration) => Folders?.Invoke(nameof(PlaybackReport), [streamId, kind, position, duration]) ?? Status.Ok;
    public int PlaybackSetAudio(nint engine, int kind) => Folders?.Invoke(nameof(PlaybackSetAudio), [kind]) ?? Status.Ok;
    public int PlaybackFailed(nint engine, long streamId, int cause, double position) => Folders?.Invoke(nameof(PlaybackFailed), [streamId, cause, position]) ?? Status.Ok;
    public int CourseSetListVisible(nint engine, bool visible) => Folders?.Invoke(nameof(CourseSetListVisible), [visible]) ?? Status.Ok;
    public int HomeShow(nint engine, bool visible) => Folders?.Invoke(nameof(HomeShow), [visible]) ?? Status.Ok;
    public int CourseLoadImage(nint engine, long courseId) => Folders?.Invoke(nameof(CourseLoadImage), [courseId]) ?? Status.Ok;
    /// <summary>The pictures that can be taken, each once.</summary>
    public Dictionary<long, byte[]> Images { get; init; } = [];
    public int CourseTakeImage(nint engine, long courseId, out nint bytes, out long count)
    {
        (bytes, count) = (0, 0);
        if (!Images.Remove(courseId, out var image)) return Status.NotFound;
        (bytes, count) = (Marshal.AllocCoTaskMem(image.Length), image.Length);
        Marshal.Copy(image, 0, bytes, image.Length);
        return Status.Ok;
    }
    public int CourseShowFiles(nint engine, long courseId) => Folders?.Invoke(nameof(CourseShowFiles), [courseId]) ?? Status.Ok;
    public int FileRename(nint engine, long courseId, string fileId, string name, bool extensionConfirmed) => Folders?.Invoke(nameof(FileRename), [courseId, fileId, name, extensionConfirmed]) ?? Status.Ok;
    public int FileMove(nint engine, long courseId, string fileId, string folder) => Folders?.Invoke(nameof(FileMove), [courseId, fileId, folder]) ?? Status.Ok;
    public int FileTrash(nint engine, long courseId, string fileId) => Folders?.Invoke(nameof(FileTrash), [courseId, fileId]) ?? Status.Ok;
    public int FileDownloadAgain(nint engine, long courseId, string fileId) => Folders?.Invoke(nameof(FileDownloadAgain), [courseId, fileId]) ?? Status.Ok;
    public int FileUndo(nint engine) => Folders?.Invoke(nameof(FileUndo), []) ?? Status.Ok;
    public int FileExcludedUpdateShown(nint engine, string fileId, string revision) => Folders?.Invoke(nameof(FileExcludedUpdateShown), [fileId, revision]) ?? Status.Ok;
    public int EngineHostTick(nint engine) => Status.Ok;
    public int EngineSetNetwork(nint engine, bool reachable, bool metered) => Status.Ok;
    public int EngineSetPower(nint engine, bool lowPower) => Status.Ok;
    public int CliExecute(nint engine, string argumentsJson, delegate* unmanaged<nint, int, nint, void> callback, nint context) => Status.Unsupported;
    public void EngineDestroy(nint engine) { }
}
