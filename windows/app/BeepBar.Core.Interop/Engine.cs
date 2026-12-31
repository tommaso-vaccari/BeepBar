using System.Runtime.InteropServices;
using System.Text.Json;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.Core.Interop;

/// <summary>An observer event as the UI sees it, on the UI thread. <see cref="Latency"/> is callback to UI (budget B4: p95 at most 16 ms).</summary>
public readonly record struct EngineEvent(int Kind, ulong Generation, TimeSpan Latency);

/// <summary>An enrolment that an agent asked for and only the user can confirm. The names are written by others on the site.</summary>
public sealed record EnrolmentRequest(string Id, string SiteName, string SiteArea, string CourseName, IReadOnlyList<string> Teachers, bool KeyRequired, bool OnSite);

/// <summary>
/// One live engine (the Core allows one per process). Events arrive on a Core thread, are handed to the UI
/// dispatcher without waiting, and are raised from there. Dispose destroys the engine, then frees the context.
/// </summary>
public sealed unsafe class Engine : IDisposable
{
    private readonly IBeepbarNative _native;
    private readonly IUiDispatcher _dispatcher;
    private readonly TimeProvider _time;
    private readonly EngineHandle _handle;
    private GCHandle _context;
    private volatile bool _disposed;
    private Action<PageCommand, ulong, string?>? _page;
    private Action<EnrolmentRequest?>? _enrolment;
    private Func<string, bool>? _openPage;
    // Continuations never run on the Core thread that completes it.
    private readonly TaskCompletionSource _shutdownReady = new(TaskCreationOptions.RunContinuationsAsynchronously);

    public event Action<EngineEvent>? EventReceived;

    private Engine(IBeepbarNative native, IUiDispatcher dispatcher, TimeProvider time, EngineHandle handle)
    {
        _native = native; _dispatcher = dispatcher; _time = time; _handle = handle;
        _context = GCHandle.Alloc(this);
    }

    /// <summary>Null with <paramref name="status"/> set when the Core refuses (including E_UNSUPPORTED before 0.2 exports).</summary>
    public static Engine? Create(IBeepbarNative native, IUiDispatcher dispatcher, TimeProvider time, string configJson, out int status)
    {
        nint raw = native.EngineCreate(configJson, out status);
        if (raw == 0) { if (status == Status.Ok) status = Status.Internal; return null; }
        var engine = new Engine(native, dispatcher, time, new EngineHandle(native, raw));
        status = native.EngineSetObserver(raw, &OnEvent, GCHandle.ToIntPtr(engine._context));
        if (status != Status.Ok) { engine.Dispose(); return null; }
        return engine;
    }

    /// <summary>Reads a model as JSON. The Core buffer is freed here; on error the result is null.</summary>
    public int Read(int model, long arg, out string? json)
    {
        json = null;
        if (_disposed) return Status.State;
        int status = _native.EngineRead(_handle.DangerousGetHandle(), model, arg, out nint buffer);
        using var core = new CoreString(_native, buffer);
        if (status == Status.Ok && !core.IsInvalid) json = core.ToString();
        return status;
    }

    /// <summary>Reads a typed snapshot from an engine created against ABI 0.2 or newer.</summary>
    /// <exception cref="JsonException">The Core reported success with an invalid or missing model.</exception>
    public int Read<T>(long arg, out T? snapshot) where T : class, IReadModel
    {
        snapshot = null;
        int status = Read(T.ModelId, arg, out string? json);
        if (status == Status.Ok)
            snapshot = ContractJson.ParseReadModel<T>(json ?? throw new JsonException("Core returned no read model"));
        return status;
    }

    /// <summary>
    /// Completes with the engine's last event after <see cref="RequestShutdown"/>. Set on the Core thread, so it can be
    /// waited for even when the UI thread no longer runs its queue (the end of the Windows session).
    /// </summary>
    public Task ShutdownReady => _shutdownReady.Task;

    /// <summary>Hands over the address the sign-in ended on. It carries the token: it goes nowhere else, logs included. The outcome is in ACCOUNT.</summary>
    /// <param name="cookiesJson">Those of Polimi in the sign-in window, for the recordings. As secret as the token.</param>
    public int CompleteLogin(string callbackUrl, string? cookiesJson = null) => _disposed ? Status.State : _native.AccountCompleteLogin(_handle.DangerousGetHandle(), callbackUrl, cookiesJson);
    /// <summary>Forgets the token. E_BUSY while a sync runs.</summary>
    public int SignOut() => _disposed ? Status.State : _native.AccountSignOut(_handle.DangerousGetHandle());
    /// <summary>Asks Moodle about the stored sign-in. The outcome is <see cref="AccountModel.CredentialCheck"/>.</summary>
    public int VerifySignIn() => _disposed ? Status.State : _native.AccountVerify(_handle.DangerousGetHandle());
    /// <summary>Asks for another courses folder. E_BUSY while a sync runs. SETTINGS shows the folder once it is adopted, COURSES why it was not.</summary>
    public int SetRoot(string absolutePath) => _disposed ? Status.State : _native.RootSet(_handle.DangerousGetHandle(), absolutePath);
    /// <summary>Reads the list of courses again. COURSES shows it, or why it could not be read.</summary>
    public int RefreshCourses() => _disposed ? Status.State : _native.CourseRefresh(_handle.DangerousGetHandle());
    /// <summary>Through <c>CourseListVisibility</c> only, which knows every surface that lists courses.</summary>
    public int SetCourseListVisible(bool visible) => _disposed ? Status.State : _native.CourseSetListVisible(_handle.DangerousGetHandle(), visible);
    /// <summary>SETTINGS shows the new value.</summary>
    public int Set(EngineSetting setting, int value) => _disposed ? Status.State : _native.SettingsSet(_handle.DangerousGetHandle(), setting, value);
    /// <summary>The Moodle site to sign in to. The engine refuses it while an account is connected.</summary>
    public int SetMoodleSite(string site) => _disposed ? Status.State : _native.SettingsSetMoodleSite(_handle.DangerousGetHandle(), site);
    /// <summary>Where the downloads of the agents go: an absolute path, null for the default. SETTINGS has the folder in effect.</summary>
    public int SetAgentDownloads(string? path) => _disposed ? Status.State : _native.SettingsSetAgentDownloads(_handle.DangerousGetHandle(), path);
    /// <summary>«it» or «en». After the SETTINGS event every model has other texts.</summary>
    public int SetLanguage(string language) => _disposed ? Status.State : _native.SettingsSetLanguage(_handle.DangerousGetHandle(), language);
    /// <summary>Every pending notification up to this id has been handed to Windows. The engine drops them.</summary>
    public int AcknowledgeNotifications(long upToId) => _disposed ? Status.State : _native.EngineNotificationsAck(_handle.DangerousGetHandle(), upToId);
    /// <summary>Starts a manual sync of every course (BEEPBAR_SCOPE_ALL).</summary>
    public int SyncAll() => _disposed ? Status.State : _native.EngineSyncStart(_handle.DangerousGetHandle(), 0, 0);
    /// <summary>Starts a manual sync of one course (BEEPBAR_SCOPE_COURSE).</summary>
    public int SyncCourse(long courseId) => _disposed ? Status.State : _native.EngineSyncStart(_handle.DangerousGetHandle(), 1, courseId);
    /// <summary>Asks the running sync to stop. What it already downloaded stays.</summary>
    public int CancelSync() => _disposed ? Status.State : _native.EngineSyncCancel(_handle.DangerousGetHandle());
    /// <summary>Carries out one of the options of a pending choice. The only call that can overwrite or move a file the user edited.</summary>
    /// <param name="option">The index into the <c>options</c> of that choice in PENDING_CHOICES.</param>
    public int ResolveChoice(string choiceId, int option) => _disposed ? Status.State : _native.ChoiceResolve(_handle.DangerousGetHandle(), choiceId, option);
    /// <summary>Runs the recovery of the folder again, or opens again a folder that could not be opened. E_STATE when nothing is blocked.</summary>
    public int RetryRecovery() => _disposed ? Status.State : _native.RecoveryRetry(_handle.DangerousGetHandle());
    /// <summary>Gives up the moves of module folders that the recovery cannot finish, then recovers. No file moves.</summary>
    public int AbandonMoves() => _disposed ? Status.State : _native.RecoveryAbandonMoves(_handle.DangerousGetHandle());
    /// <summary>Answers yes to the question in ROOT. E_STATE for any other than the current one.</summary>
    public int ConfirmRoot(long confirmationId) => _disposed ? Status.State : _native.RootConfirm(_handle.DangerousGetHandle(), confirmationId);
    /// <summary>Opens «Organizza le cartelle» for a course; ORGANIZE has the sheet. E_BUSY while files move.</summary>
    public int OrganizeOpen(long courseId, bool restore) => _disposed ? Status.State : _native.OrganizeOpen(_handle.DangerousGetHandle(), courseId, restore);
    /// <summary>Plans a layout. E_STATE for the current one, and for a course that could not be read.</summary>
    public int OrganizePreview(LayoutChoice layout, bool moveEditedFiles) => _disposed ? Status.State : _native.OrganizePreview(_handle.DangerousGetHandle(), (int)layout, moveEditedFiles);
    public int OrganizeBack() => _disposed ? Status.State : _native.OrganizeBack(_handle.DangerousGetHandle());
    /// <summary>Moves the files of the plan in ORGANIZE. E_STATE for any other.</summary>
    public int OrganizeApply(long planId) => _disposed ? Status.State : _native.OrganizeApply(_handle.DangerousGetHandle(), planId);
    public int OrganizeClose() => _disposed ? Status.State : _native.OrganizeClose(_handle.DangerousGetHandle());
    /// <summary>Opens «Cartelle dei moduli» for a course; MODULE_FOLDERS has the sheet.</summary>
    public int ModuleFoldersOpen(long courseId) => _disposed ? Status.State : _native.ModuleFoldersOpen(_handle.DangerousGetHandle(), courseId);
    /// <summary>Plans a folder for a module, relative to the course's; null goes back to Moodle's layout.</summary>
    public int ModuleFoldersPreview(long moduleId, string? folder) => _disposed ? Status.State : _native.ModuleFoldersPreview(_handle.DangerousGetHandle(), moduleId, folder);
    /// <summary>Moves the files of the plan in MODULE_FOLDERS. E_STATE for any other.</summary>
    public int ModuleFoldersApply(string planId) => _disposed ? Status.State : _native.ModuleFoldersApply(_handle.DangerousGetHandle(), planId);
    /// <summary>Drops the rule of a module that is gone from Moodle. Its files stay.</summary>
    public int ModuleFoldersDeleteRule(long moduleId) => _disposed ? Status.State : _native.ModuleFoldersDeleteRule(_handle.DangerousGetHandle(), moduleId);
    public int ModuleFoldersClose() => _disposed ? Status.State : _native.ModuleFoldersClose(_handle.DangerousGetHandle());
    /// <summary>Starts or stops syncing a course; its files stay. Ignored on a list that was not confirmed in this session.</summary>
    public int SetCourseEnabled(long courseId, bool enabled) => _disposed ? Status.State : _native.CourseSetEnabled(_handle.DangerousGetHandle(), courseId, enabled);
    /// <summary>Moves the folder of a course. COURSES has renamingCourseId while it runs and renameErrors when it fails.</summary>
    public int RenameCourseFolder(long courseId, string name) => _disposed ? Status.State : _native.CourseRenameFolder(_handle.DangerousGetHandle(), courseId, name);
    public int SetCourseColor(long courseId, int hue) => _disposed ? Status.State : _native.CourseSetColor(_handle.DangerousGetHandle(), courseId, hue);
    /// <summary>The synced courses go back to their automatic colour.</summary>
    public int ResetCourseColors() => _disposed ? Status.State : _native.CourseResetColors(_handle.DangerousGetHandle());
    /// <summary>Off forgets the Polimi session, the lists and the progress; the Watchlist and the added lessons stay. On starts the sign-in.</summary>
    public int SetRecordingsEnabled(bool enabled) => _disposed ? Status.State : _native.RecordingsSetEnabled(_handle.DangerousGetHandle(), enabled);
    public int SignInToRecordings() => _disposed ? Status.State : _native.RecordingsSignIn(_handle.DangerousGetHandle());
    public int ShowRecordingsAccount() => _disposed ? Status.State : _native.RecordingsShowAccount(_handle.DangerousGetHandle());
    public int SetRecordingsEmail(string? email) => _disposed ? Status.State : _native.RecordingsSetEmail(_handle.DangerousGetHandle(), email);
    public int ForgetStudyData() => _disposed ? Status.State : _native.RecordingsForgetStudyData(_handle.DangerousGetHandle());
    public int RetryStudyDeletion() => _disposed ? Status.State : _native.RecordingsRetryStudyDeletion(_handle.DangerousGetHandle());
    public int RetrySessionDeletion() => _disposed ? Status.State : _native.RecordingsRetrySessionDeletion(_handle.DangerousGetHandle());
    /// <summary>0: all the synced courses. Without <paramref name="force"/> a list younger than five minutes stays.</summary>
    public int RefreshRecordings(long courseId, bool force) => _disposed ? Status.State : _native.RecordingsRefresh(_handle.DangerousGetHandle(), courseId, force);
    public int MarkRecordingsSeen(long courseId) => _disposed ? Status.State : _native.RecordingsMarkSeen(_handle.DangerousGetHandle(), courseId);
    /// <summary>What an «Annulla» does: the engine's own undo (#933). <c>SetLessonDone(false)</c> is the student's
    /// untick, after which playback does not complete the lesson again.</summary>
    public int UndoLessonDone(string lessonId) => _disposed ? Status.State : _native.RecordingsUndoDone(_handle.DangerousGetHandle(), lessonId);
    /// <summary>A course, or with 0 What's New, was opened: the last sync's file news there are read (#933).</summary>
    public int MarkFileNewsSeen(long courseId) => _disposed ? Status.State : _native.NewsMarkSeen(_handle.DangerousGetHandle(), courseId);
    /// <summary>E_BUSY while a session is active: ask, then <see cref="ReplaceTimer"/>. STUDY_TIMER has the state.</summary>
    public int StartTimer(TimerMode mode, int minutes) => _disposed ? Status.State : _native.TimerStart(_handle.DangerousGetHandle(), mode, minutes);
    public int ReplaceTimer(TimerMode mode, int minutes) => _disposed ? Status.State : _native.TimerReplace(_handle.DangerousGetHandle(), mode, minutes);
    public int PauseTimer() => _disposed ? Status.State : _native.TimerPause(_handle.DangerousGetHandle());
    /// <summary>Also starts the study phase that waits.</summary>
    public int ResumeTimer() => _disposed ? Status.State : _native.TimerResume(_handle.DangerousGetHandle());
    /// <summary>Pomodoro: ends the phase now, without an alert.</summary>
    public int SkipTimerPhase() => _disposed ? Status.State : _native.TimerSkip(_handle.DangerousGetHandle());
    /// <summary>Cancel or reset.</summary>
    public int StopTimer() => _disposed ? Status.State : _native.TimerStop(_handle.DangerousGetHandle());
    /// <summary>After the system wakes and when its clock changes.</summary>
    public int RefreshTimer() => _disposed ? Status.State : _native.TimerRefresh(_handle.DangerousGetHandle());
    /// <summary>Applies from the next phase.</summary>
    public int SetPomodoro(int studyMinutes, int shortBreakMinutes, int longBreakMinutes, int longBreakEvery) =>
        _disposed ? Status.State : _native.TimerSetPomodoro(_handle.DangerousGetHandle(), studyMinutes, shortBreakMinutes, longBreakMinutes, longBreakEvery);
    /// <summary><paramref name="leavesWatchlist"/>: a tick given in the Watchlist also takes the lesson off it.</summary>
    public int SetLessonDone(string lessonId, bool done, bool leavesWatchlist) => _disposed ? Status.State : _native.RecordingsSetDone(_handle.DangerousGetHandle(), lessonId, done, leavesWatchlist);
    public int SetAllLessonsDone(long courseId, bool done) => _disposed ? Status.State : _native.RecordingsSetAllDone(_handle.DangerousGetHandle(), courseId, done);
    public int SetLessonWatchlisted(string lessonId, long courseId, bool on) => _disposed ? Status.State : _native.RecordingsSetWatchlisted(_handle.DangerousGetHandle(), lessonId, courseId, on);
    /// <summary>0: without a course, in the Watchlist only. Busy: the link is already there.</summary>
    public int AddLesson(string link, string title, long courseId) => _disposed ? Status.State : _native.RecordingsAddLesson(_handle.DangerousGetHandle(), link, title, courseId);
    /// <summary>Only a lesson added from a link.</summary>
    public int DeleteLesson(string lessonId) => _disposed ? Status.State : _native.RecordingsDeleteLesson(_handle.DangerousGetHandle(), lessonId);
    /// <summary>The page of the lesson on Webex: <see cref="Contract.PlaybackModel.Link"/>, once it is found.</summary>
    public int FindLessonLink(string lessonId) => _disposed ? Status.State : _native.RecordingsFindLink(_handle.DangerousGetHandle(), lessonId);
    /// <summary>The engine finds the stream: <see cref="Model.Playback"/>. 0: the course is not known.</summary>
    public int OpenPlayback(string lessonId, long courseId) => _disposed ? Status.State : _native.PlaybackOpen(_handle.DangerousGetHandle(), lessonId, courseId);
    /// <summary>Seconds. What is said of an earlier stream is ignored. Playing is for every few seconds and publishes nothing.</summary>
    public int ReportPlayback(long streamId, PlaybackReportKind kind, double position, double duration) => _disposed ? Status.State : _native.PlaybackReport(_handle.DangerousGetHandle(), streamId, (int)kind, position, duration);
    /// <summary>For the lecture in the player and the next ones.</summary>
    public int SetAudio(AudioKind kind) => _disposed ? Status.State : _native.PlaybackSetAudio(_handle.DangerousGetHandle(), (int)kind);
    /// <summary>A negative position: it never started.</summary>
    public int ReportPlaybackFailure(long streamId, PlaybackFailure cause, double position) => _disposed ? Status.State : _native.PlaybackFailed(_handle.DangerousGetHandle(), streamId, (int)cause, position);
    /// <summary>Home is on screen: the files of its courses are read now and after every sync.</summary>
    public int ShowHome(bool visible) => _disposed ? Status.State : _native.HomeShow(_handle.DangerousGetHandle(), visible);
    /// <summary>Loads the Moodle picture of a course; <see cref="EngineEventKind.CourseImages"/> says when one can be taken.</summary>
    public int LoadCourseImage(long courseId) => _disposed ? Status.State : _native.CourseLoadImage(_handle.DangerousGetHandle(), courseId);

    /// <summary>The picture as Moodle sent it, once. Its type and its size are not checked. Null on error.</summary>
    public int TakeCourseImage(long courseId, out byte[]? picture)
    {
        picture = null;
        if (_disposed) return Status.State;
        int status = _native.CourseTakeImage(_handle.DangerousGetHandle(), courseId, out nint buffer, out long count);
        using var core = new CoreString(_native, buffer);
        if (status != Status.Ok || core.IsInvalid) return status;
        picture = new byte[checked((int)count)];
        Marshal.Copy(buffer, picture, 0, picture.Length);
        return status;
    }

    /// <summary>The page of a course is on screen: its files are read now and after every sync. 0 when no page is, which drops an action still waiting for a sync.</summary>
    public int ShowCourseFiles(long courseId) => _disposed ? Status.State : _native.CourseShowFiles(_handle.DangerousGetHandle(), courseId);
    /// <summary>Another extension comes back as the problem confirmExtension: ask, then send it again confirmed.</summary>
    public int RenameFile(long courseId, string fileId, string name, bool extensionConfirmed) => _disposed ? Status.State : _native.FileRename(_handle.DangerousGetHandle(), courseId, fileId, name, extensionConfirmed);
    /// <summary><paramref name="folder"/> is inside the folder of the course, with '/'; "" is that folder itself.</summary>
    public int MoveFile(long courseId, string fileId, string folder) => _disposed ? Status.State : _native.FileMove(_handle.DangerousGetHandle(), courseId, fileId, folder);
    /// <summary>To the Recycle Bin. A synced file is left out of the next syncs. Undo cannot take it back on Windows: <see cref="DownloadFileAgain"/> can.</summary>
    public int TrashFile(long courseId, string fileId) => _disposed ? Status.State : _native.FileTrash(_handle.DangerousGetHandle(), courseId, fileId);
    /// <summary>E_STATE for a file that is not excluded.</summary>
    public int DownloadFileAgain(long courseId, string fileId) => _disposed ? Status.State : _native.FileDownloadAgain(_handle.DangerousGetHandle(), courseId, fileId);
    /// <summary>Takes back the last action on a file, of any course.</summary>
    public int UndoFileChange() => _disposed ? Status.State : _native.FileUndo(_handle.DangerousGetHandle());
    /// <summary>The line about this update of an excluded file was on screen: it is not reported again. E_BUSY while a sync runs.</summary>
    public int ExcludedUpdateShown(string fileId, string revision) => _disposed ? Status.State : _native.FileExcludedUpdateShown(_handle.DangerousGetHandle(), fileId, revision);
    public int HostTick() => _disposed ? Status.State : _native.EngineHostTick(_handle.DangerousGetHandle());
    public int SetNetwork(bool reachable, bool metered) => _disposed ? Status.State : _native.EngineSetNetwork(_handle.DangerousGetHandle(), reachable, metered);
    public int SetPower(bool lowPower) => _disposed ? Status.State : _native.EngineSetPower(_handle.DangerousGetHandle(), lowPower);

    /// <summary>
    /// Runs one command of the agent CLI. On <see cref="Status.Ok"/>, <paramref name="completion"/> gets the exit code
    /// and the JSON document exactly once, on a Core thread: it must not block or call the engine. Disposing the engine
    /// completes the commands in flight as cancelled before it returns.
    /// </summary>
    public int ExecuteCli(string argumentsJson, Action<int, string> completion)
    {
        if (_disposed) return Status.State;
        var context = GCHandle.Alloc(completion);
        int status = _native.CliExecute(_handle.DangerousGetHandle(), argumentsJson, &OnCliAnswer, GCHandle.ToIntPtr(context));
        if (status != Status.Ok) context.Free();
        return status;
    }

    [UnmanagedCallersOnly]
    private static void OnCliAnswer(nint context, int exitCode, nint json)
    {
        try
        {
            var handle = GCHandle.FromIntPtr(context);
            var completion = (Action<int, string>)handle.Target!;
            handle.Free();
            completion(exitCode, Marshal.PtrToStringUTF8(json) ?? "{}"); // the buffer is the Core's, valid only here
        }
        catch { /* an exception must not cross into native code */ }
    }

    /// <summary>
    /// From here on the engine has a browser for the recordings. <paramref name="carryOut"/> gets its commands on the UI
    /// thread, in order: what it is, its number and the text it needs. E_UNSUPPORTED with a Core that has none.
    /// </summary>
    public int HostPage(Action<PageCommand, ulong, string?> carryOut)
    {
        if (_disposed) return Status.State;
        _page = carryOut;
        return _native.HostSetPage(_handle.DangerousGetHandle(), &OnPage, GCHandle.ToIntPtr(_context));
    }

    public int ReportPage(PageEvent what, ulong command, ulong navigation, string? url, bool isLoading)
        => _disposed ? Status.State : _native.HostPageEvent(_handle.DangerousGetHandle(), (int)what, command, navigation, url, isLoading);
    public int AnswerPage(ulong request, string? text, string? url, bool isLoading)
        => _disposed ? Status.State : _native.HostPageAnswer(_handle.DangerousGetHandle(), request, text, url, isLoading);
    /// <summary>Whether the browser goes on. Waits for the engine, for a moment: a browser wants to know before its event returns.</summary>
    public bool AskPage(PageQuestion question, ulong command, string? url, int value)
        => !_disposed && _native.HostPageDecide(_handle.DangerousGetHandle(), (int)question, command, url, value) == 1;

    // Runs on a Core thread, like OnEvent.
    [UnmanagedCallersOnly]
    private static void OnPage(nint context, int command, ulong number, nint text)
    {
        try
        {
            if (GCHandle.FromIntPtr(context).Target is not Engine engine) return;
            string? copy = Marshal.PtrToStringUTF8(text); // the buffer is the Core's, valid only here
            engine._dispatcher.TryEnqueue(() => { if (!engine._disposed) engine._page?.Invoke((PageCommand)command, number, copy); });
        }
        catch { /* an exception must not cross into native code */ }
    }

    /// <summary>
    /// From here on an agent can ask for an enrolment. <paramref name="changed"/> gets the request to show on the UI thread,
    /// null when there is none. <paramref name="openPage"/> runs on a Core thread: it opens the page in the user's browser and
    /// says whether it did, without waiting for the UI. E_UNSUPPORTED with a Core that has no enrolments.
    /// </summary>
    public int HostEnrolment(Action<EnrolmentRequest?> changed, Func<string, bool> openPage)
    {
        if (_disposed) return Status.State;
        (_enrolment, _openPage) = (changed, openPage);
        return _native.HostSetEnrolment(_handle.DangerousGetHandle(), &OnEnrolment, &OnOpenPage, GCHandle.ToIntPtr(_context));
    }

    /// <summary>The user's answer. The key goes nowhere else, logs included.</summary>
    public int AnswerEnrolment(string id, bool confirmed, string? key)
    {
        if (_disposed) return Status.State;
        nint copy = Marshal.StringToCoTaskMemUTF8(key);
        try { return _native.EnrolmentAnswer(_handle.DangerousGetHandle(), id, confirmed, copy); }
        finally { Marshal.ZeroFreeCoTaskMemUTF8(copy); }
    }

    // Runs on a Core thread, like OnEvent.
    [UnmanagedCallersOnly]
    private static void OnEnrolment(nint context, nint json)
    {
        try
        {
            if (GCHandle.FromIntPtr(context).Target is not Engine engine) return;
            string? copy = Marshal.PtrToStringUTF8(json); // the buffer is the Core's, valid only here
            EnrolmentRequest? request = null;
            try { if (copy is not null) request = JsonSerializer.Deserialize<EnrolmentRequest>(copy, ContractJson.Runtime); }
            catch (JsonException) { } // nothing that can be asked: the one on screen is over all the same
            engine._dispatcher.TryEnqueue(() => { if (!engine._disposed) engine._enrolment?.Invoke(request); });
        }
        catch { /* an exception must not cross into native code */ }
    }

    // Runs on a Core thread, which waits for the answer.
    [UnmanagedCallersOnly]
    private static int OnOpenPage(nint context, nint url)
    {
        try
        {
            return GCHandle.FromIntPtr(context).Target is Engine { _disposed: false, _openPage: { } open } && Marshal.PtrToStringUTF8(url) is { } page && open(page) ? 1 : 0;
        }
        catch { return 0; } // an exception must not cross into native code
    }

    public int RequestShutdown() => _disposed ? Status.State : _native.EngineRequestShutdown(_handle.DangerousGetHandle());

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        _handle.Dispose(); // beepbar_engine_destroy clears the observer first and no callback follows it
        if (_context.IsAllocated) _context.Free();
    }

    // Runs on a Core thread: never throw, never block, never call beepbar_*.
    [UnmanagedCallersOnly]
    private static void OnEvent(nint context, int kind, ulong generation)
    {
        try
        {
            if (GCHandle.FromIntPtr(context).Target is Engine engine) engine.Post(kind, generation);
        }
        catch { /* an exception must not cross into native code */ }
    }

    private void Post(int kind, ulong generation)
    {
        if (kind == EngineEventKind.ShutdownReady) _shutdownReady.TrySetResult();
        long received = _time.GetTimestamp();
        _dispatcher.TryEnqueue(() =>
        {
            if (!_disposed) EventReceived?.Invoke(new EngineEvent(kind, generation, _time.GetElapsedTime(received)));
        });
    }
}
