using System.Runtime.InteropServices;
using BeepBar.Core.Interop;

namespace BeepBar.Tests;

/// <summary>Stands in for BeepbarCore.dll. Raise() calls the real [UnmanagedCallersOnly] observer through its function pointer.</summary>
internal sealed unsafe class FakeBeepbarNative : IBeepbarNative
{
    public uint Version = AbiCheck.Expected;
    public bool CoreMissing;
    public bool MissingAbiExport;
    public int CreateStatus = Status.Ok;
    public string ModelJson = "{}";
    public int ReadStatus = Status.Ok;
    public (int Model, long Arg) LastRead;
    public int SetObserverStatus = Status.Ok;
    public bool? ContextAliveAtDestroy;

    public int Destroyed, StringsAllocated, StringsFreed;
    private delegate* unmanaged<nint, int, ulong, void> _callback;
    private nint _context;

    public uint AbiVersion() => CoreMissing ? throw new DllNotFoundException("BeepbarCore")
        : MissingAbiExport ? throw new EntryPointNotFoundException("beepbar_abi_version") : Version;

    public nint EngineCreate(string configJson, out int status)
    {
        status = CreateStatus;
        return status == Status.Ok ? 0x1000 : 0;
    }

    public int EngineSetObserver(nint engine, delegate* unmanaged<nint, int, ulong, void> callback, nint context)
    {
        _callback = callback; _context = context;
        return SetObserverStatus;
    }

    public int EngineRead(nint engine, int model, long arg, out nint json)
    {
        LastRead = (model, arg);
        json = 0;
        if (ReadStatus != Status.Ok) return ReadStatus;
        json = Marshal.StringToCoTaskMemUTF8(ModelJson);
        StringsAllocated++;
        return Status.Ok;
    }

    public int ShutdownStatus = Status.Ok, TickStatus = Status.Ok;
    public int ShutdownRequests, Ticks;
    public Action? OnShutdownRequest;
    /// <summary>Host signals in the order the engine received them.</summary>
    public readonly List<string> Signals = [];

    public int EngineRequestShutdown(nint engine) { ShutdownRequests++; OnShutdownRequest?.Invoke(); return ShutdownStatus; }
    public int EngineHostTick(nint engine) { Ticks++; Signals.Add("tick"); return TickStatus; }
    public int EngineSetNetwork(nint engine, bool reachable, bool metered) { Signals.Add($"network reachable={reachable} metered={metered}"); return Status.Ok; }
    public int AccountCompleteLogin(nint engine, string callbackUrl, string? cookiesJson) { Signals.Add($"login {callbackUrl}{cookiesJson}"); return Status.Ok; }
    public int EngineNotificationsAck(nint engine, long upToId) { Signals.Add($"ack {upToId}"); return Status.Ok; }
    public int RootSet(nint engine, string absolutePath) { Signals.Add($"root {absolutePath}"); return Status.Ok; }
    public int CourseRefresh(nint engine) { Signals.Add("refresh"); return Status.Ok; }
    public int SettingsSet(nint engine, EngineSetting setting, int value) { Signals.Add($"{setting} {value}"); return Status.Ok; }
    public int SettingsSetMoodleSite(nint engine, string site) { Signals.Add($"site {site}"); return Status.Ok; }
    public int SettingsSetAgentDownloads(nint engine, string? path) { Signals.Add($"agent downloads {path ?? "null"}"); return Status.Ok; }
    public int SettingsSetLanguage(nint engine, string language) { Signals.Add($"language {language}"); return Status.Ok; }
    public int AccountSignOut(nint engine) { Signals.Add("sign out"); return Status.Ok; }
    public int AccountVerify(nint engine) { Signals.Add("verify"); return Status.Ok; }
    public int EngineSyncStart(nint engine, int scope, long courseId) { Signals.Add($"sync scope={scope} course={courseId}"); return Status.Ok; }
    public int EngineSyncCancel(nint engine) { Signals.Add("cancel"); return Status.Ok; }
    public int ChoiceResolve(nint engine, string choiceId, int option) { Signals.Add($"resolve {choiceId} option={option}"); return Status.Ok; }
    public int RecoveryRetry(nint engine) { Signals.Add("recovery retry"); return Status.Ok; }
    public int RecoveryAbandonMoves(nint engine) { Signals.Add("recovery abandon"); return Status.Ok; }
    public int RootConfirm(nint engine, long confirmationId) { Signals.Add($"root confirm {confirmationId}"); return Status.Ok; }
    public int OrganizeOpen(nint engine, long courseId, bool restore) { Signals.Add($"OrganizeOpen {courseId} {restore}"); return Status.Ok; }
    public int OrganizePreview(nint engine, int layout, bool moveEditedFiles) { Signals.Add($"OrganizePreview {layout} {moveEditedFiles}"); return Status.Ok; }
    public int OrganizeBack(nint engine) { Signals.Add($"OrganizeBack"); return Status.Ok; }
    public int OrganizeApply(nint engine, long planId) { Signals.Add($"OrganizeApply {planId}"); return Status.Ok; }
    public int OrganizeClose(nint engine) { Signals.Add($"OrganizeClose"); return Status.Ok; }
    public int ModuleFoldersOpen(nint engine, long courseId) { Signals.Add($"ModuleFoldersOpen {courseId}"); return Status.Ok; }
    public int ModuleFoldersPreview(nint engine, long moduleId, string? folder) { Signals.Add($"ModuleFoldersPreview {moduleId} {folder}"); return Status.Ok; }
    public int ModuleFoldersApply(nint engine, string planId) { Signals.Add($"ModuleFoldersApply {planId}"); return Status.Ok; }
    public int ModuleFoldersDeleteRule(nint engine, long moduleId) { Signals.Add($"ModuleFoldersDeleteRule {moduleId}"); return Status.Ok; }
    public int ModuleFoldersClose(nint engine) { Signals.Add($"ModuleFoldersClose"); return Status.Ok; }
    public int CourseSetEnabled(nint engine, long courseId, bool enabled) { Signals.Add($"CourseSetEnabled {courseId} {enabled}"); return Status.Ok; }
    public int CourseRenameFolder(nint engine, long courseId, string name) { Signals.Add($"CourseRenameFolder {courseId} {name}"); return Status.Ok; }
    public int CourseSetColor(nint engine, long courseId, int hue) { Signals.Add($"CourseSetColor {courseId} {hue}"); return Status.Ok; }
    public int CourseResetColors(nint engine) { Signals.Add("CourseResetColors"); return Status.Ok; }
    public int RecordingsSetEnabled(nint engine, bool enabled) { Signals.Add($"RecordingsSetEnabled {enabled}"); return Status.Ok; }
    public int RecordingsSignIn(nint engine) { Signals.Add($"RecordingsSignIn"); return Status.Ok; }
    public int RecordingsShowAccount(nint engine) { Signals.Add("RecordingsShowAccount"); return Status.Ok; }
    public int RecordingsSetEmail(nint engine, string? email) { Signals.Add("RecordingsSetEmail"); return Status.Ok; }
    public int RecordingsForgetStudyData(nint engine) { Signals.Add("RecordingsForgetStudyData"); return Status.Ok; }
    public int RecordingsRetryStudyDeletion(nint engine) { Signals.Add("RecordingsRetryStudyDeletion"); return Status.Ok; }
    public int RecordingsRetrySessionDeletion(nint engine) { Signals.Add("RecordingsRetrySessionDeletion"); return Status.Ok; }
    public int RecordingsRefresh(nint engine, long courseId, bool force) { Signals.Add($"RecordingsRefresh {courseId} {force}"); return Status.Ok; }
    public int RecordingsMarkSeen(nint engine, long courseId) { Signals.Add($"RecordingsMarkSeen {courseId}"); return Status.Ok; }
    public int RecordingsUndoDone(nint engine, string lessonId) { Signals.Add($"RecordingsUndoDone {lessonId}"); return Status.Ok; }
    public int NewsMarkSeen(nint engine, long courseId) { Signals.Add($"NewsMarkSeen {courseId}"); return Status.Ok; }
    public int TimerStart(nint engine, TimerMode mode, int minutes) { Signals.Add($"TimerStart {mode} {minutes}"); return Status.Ok; }
    public int TimerReplace(nint engine, TimerMode mode, int minutes) { Signals.Add($"TimerReplace {mode} {minutes}"); return Status.Ok; }
    public int TimerPause(nint engine) { Signals.Add("TimerPause"); return Status.Ok; }
    public int TimerResume(nint engine) { Signals.Add("TimerResume"); return Status.Ok; }
    public int TimerSkip(nint engine) { Signals.Add("TimerSkip"); return Status.Ok; }
    public int TimerStop(nint engine) { Signals.Add("TimerStop"); return Status.Ok; }
    public int TimerRefresh(nint engine) { Signals.Add("TimerRefresh"); return Status.Ok; }
    public int TimerSetPomodoro(nint engine, int studyMinutes, int shortBreakMinutes, int longBreakMinutes, int longBreakEvery) { Signals.Add($"TimerSetPomodoro {studyMinutes} {shortBreakMinutes} {longBreakMinutes} {longBreakEvery}"); return Status.Ok; }
    public int RecordingsSetDone(nint engine, string lessonId, bool done, bool leavesWatchlist) { Signals.Add($"RecordingsSetDone {lessonId} {done} {leavesWatchlist}"); return Status.Ok; }
    public int RecordingsSetAllDone(nint engine, long courseId, bool done) { Signals.Add($"RecordingsSetAllDone {courseId} {done}"); return Status.Ok; }
    public int RecordingsSetWatchlisted(nint engine, string lessonId, long courseId, bool on) { Signals.Add($"RecordingsSetWatchlisted {lessonId} {courseId} {on}"); return Status.Ok; }
    public int RecordingsAddLesson(nint engine, string link, string title, long courseId) { Signals.Add($"RecordingsAddLesson {link} {title} {courseId}"); return Status.Ok; }
    public int RecordingsDeleteLesson(nint engine, string lessonId) { Signals.Add($"RecordingsDeleteLesson {lessonId}"); return Status.Ok; }
    public int RecordingsFindLink(nint engine, string lessonId) { Signals.Add($"RecordingsFindLink {lessonId}"); return Status.Ok; }
    public int PlaybackOpen(nint engine, string lessonId, long courseId) { Signals.Add($"PlaybackOpen {lessonId} {courseId}"); return Status.Ok; }
    public int PlaybackReport(nint engine, long streamId, int kind, double position, double duration) { Signals.Add($"PlaybackReport {streamId} {kind} {position} {duration}"); return Status.Ok; }
    public int PlaybackSetAudio(nint engine, int kind) { Signals.Add($"PlaybackSetAudio {kind}"); return Status.Ok; }
    public int PlaybackFailed(nint engine, long streamId, int cause, double position) { Signals.Add($"PlaybackFailed {streamId} {cause} {position}"); return Status.Ok; }
    public int CourseShowFiles(nint engine, long courseId) { Signals.Add($"CourseShowFiles {courseId}"); return Status.Ok; }
    public int CourseLoadImage(nint engine, long courseId) { Signals.Add($"CourseLoadImage {courseId}"); return Status.Ok; }
    public byte[]? Image;
    public int CourseTakeImage(nint engine, long courseId, out nint bytes, out long count)
    {
        (bytes, count) = (0, 0);
        if (Image is not { } image) return Status.NotFound;
        (bytes, count) = (Marshal.AllocCoTaskMem(image.Length), image.Length);
        Marshal.Copy(image, 0, bytes, image.Length);
        StringsAllocated++;
        return Status.Ok;
    }
    public int CourseSetListVisible(nint engine, bool visible) { Signals.Add($"list {visible}"); return Status.Ok; }
    public int HomeShow(nint engine, bool visible) { Signals.Add($"HomeShow {visible}"); return Status.Ok; }
    public int FileRename(nint engine, long courseId, string fileId, string name, bool extensionConfirmed) { Signals.Add($"FileRename {courseId} {fileId} {name} {extensionConfirmed}"); return Status.Ok; }
    public int FileMove(nint engine, long courseId, string fileId, string folder) { Signals.Add($"FileMove {courseId} {fileId} {folder}"); return Status.Ok; }
    public int FileTrash(nint engine, long courseId, string fileId) { Signals.Add($"FileTrash {courseId} {fileId}"); return Status.Ok; }
    public int FileDownloadAgain(nint engine, long courseId, string fileId) { Signals.Add($"FileDownloadAgain {courseId} {fileId}"); return Status.Ok; }
    public int FileUndo(nint engine) { Signals.Add($"FileUndo"); return Status.Ok; }
    public int FileExcludedUpdateShown(nint engine, string fileId, string revision) { Signals.Add($"FileExcludedUpdateShown {fileId} {revision}"); return Status.Ok; }
    public int EngineSetPower(nint engine, bool lowPower) { Signals.Add($"power low={lowPower}"); return Status.Ok; }

    private delegate* unmanaged<nint, int, ulong, nint, void> _page;
    public int Decision = 1;
    public int HostSetPage(nint engine, delegate* unmanaged<nint, int, ulong, nint, void> callback, nint context) { _page = callback; return Status.Ok; }
    public int HostPageEvent(nint engine, int what, ulong command, ulong navigation, string? url, bool isLoading) { Signals.Add($"page event {what} command={command} navigation={navigation} {url} {isLoading}"); return Status.Ok; }
    public int HostPageAnswer(nint engine, ulong request, string? text, string? url, bool isLoading) { Signals.Add($"page answer {request} {text ?? "null"} {isLoading}"); return Status.Ok; }
    public int HostPageDecide(nint engine, int question, ulong command, string? url, int value) { Signals.Add($"page ask {question} {url} {value}"); return Decision; }
    public void Page(int command, ulong number, string? text)
    {
        nint copy = Marshal.StringToCoTaskMemUTF8(text);
        _page(_context, command, number, copy);
        Marshal.FreeCoTaskMem(copy);
    }

    private delegate* unmanaged<nint, nint, void> _enrolment;
    private delegate* unmanaged<nint, nint, int> _openPage;
    public int HostSetEnrolment(nint engine, delegate* unmanaged<nint, nint, void> changed, delegate* unmanaged<nint, nint, int> openPage, nint context) { _enrolment = changed; _openPage = openPage; return Status.Ok; }
    public int EnrolmentAnswer(nint engine, string id, bool confirmed, nint key) { Signals.Add($"enrolment {id} {confirmed} {Marshal.PtrToStringUTF8(key) ?? "null"}"); return Status.Ok; }
    public void Enrolment(string? json)
    {
        nint copy = Marshal.StringToCoTaskMemUTF8(json);
        _enrolment(_context, copy);
        Marshal.FreeCoTaskMem(copy);
    }
    public int OpenPage(string? url)
    {
        nint copy = Marshal.StringToCoTaskMemUTF8(url);
        try { return _openPage(_context, copy); }
        finally { Marshal.FreeCoTaskMem(copy); }
    }

    public int CliStatus = Status.Ok;
    public readonly List<string> CliRequests = [];
    private readonly List<(nint Callback, nint Context)> _commands = [];

    public int CliExecute(nint engine, string argumentsJson, delegate* unmanaged<nint, int, nint, void> callback, nint context)
    {
        CliRequests.Add(argumentsJson);
        if (CliStatus == Status.Ok) _commands.Add(((nint)callback, context));
        return CliStatus;
    }

    /// <summary>Simulates the Core answering the oldest command.</summary>
    public void AnswerCli(int exitCode, string json)
    {
        var (callback, context) = _commands[0];
        _commands.RemoveAt(0);
        nint text = Marshal.StringToCoTaskMemUTF8(json);
        try { ((delegate* unmanaged<nint, int, nint, void>)callback)(context, exitCode, text); }
        finally { Marshal.FreeCoTaskMem(text); }
    }

    public void EngineDestroy(nint engine)
    {
        Destroyed++;
        // The observer context must outlive destroy: the Core may still be finishing a callback.
        ContextAliveAtDestroy = _context != 0 && GCHandle.FromIntPtr(_context).IsAllocated;
        _callback = null;
    }

    public void StringFree(nint buffer) { StringsFreed++; Marshal.FreeCoTaskMem(buffer); }

    /// <summary>Simulates a Core thread delivering an event.</summary>
    public void Raise(int kind, ulong generation) => _callback(_context, kind, generation);
}

internal sealed class FakeDispatcher : IUiDispatcher
{
    private readonly Queue<Action> _queue = new();
    public int Pending => _queue.Count;
    public bool Throw;
    public bool TryEnqueue(Action action) { if (Throw) throw new InvalidOperationException("dispatcher gone"); _queue.Enqueue(action); return true; }
    public void Pump() { while (_queue.Count > 0) _queue.Dequeue()(); }
}
