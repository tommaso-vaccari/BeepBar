namespace BeepBar.Core.Interop;

/// <summary>
/// The native surface the app uses, so tests run against <c>FakeBeepbarNative</c> and the real DLL is only touched
/// by <see cref="BeepbarNative"/>. Engine handles and buffers are raw <see cref="nint"/> here; the SafeHandle types
/// (<see cref="EngineHandle"/>, <see cref="CoreString"/>) own them above this line.
/// Commands (sign-in, sync, settings) are bound in <c>NativeMethods</c> and join this interface when a screen needs them.
/// </summary>
public unsafe interface IBeepbarNative
{
    /// <summary>The 0.1 export. May throw DllNotFoundException when the Core DLL is absent.</summary>
    uint AbiVersion();

    /// <summary>0 with <paramref name="status"/> set on failure (E_UNSUPPORTED while the 0.2 export is missing).</summary>
    nint EngineCreate(string configJson, out int status);
    int EngineSetObserver(nint engine, delegate* unmanaged<nint, int, ulong, void> callback, nint context);
    int EngineRead(nint engine, int model, long arg, out nint json);
    int EngineRequestShutdown(nint engine);
    /// <summary>Ok means <paramref name="callback"/> is then called exactly once, on a Core thread (0.3).</summary>
    int CliExecute(nint engine, string argumentsJson, delegate* unmanaged<nint, int, nint, void> callback, nint context);
    /// <summary>The browser for the recordings (0.3). <paramref name="callback"/> runs on a Core thread, one command at a time.</summary>
    int HostSetPage(nint engine, delegate* unmanaged<nint, int, ulong, nint, void> callback, nint context);
    int HostPageEvent(nint engine, int what, ulong command, ulong navigation, string? url, bool isLoading);
    int HostPageAnswer(nint engine, ulong request, string? text, string? url, bool isLoading);
    /// <summary>1 when the browser goes on.</summary>
    int HostPageDecide(nint engine, int question, ulong command, string? url, int value);
    /// <summary>The question of an enrolment that an agent asked for (0.3). Both callbacks run on a Core thread; the second returns nonzero when the page was opened.</summary>
    int HostSetEnrolment(nint engine, delegate* unmanaged<nint, nint, void> changed, delegate* unmanaged<nint, nint, int> openPage, nint context);
    /// <param name="key">UTF-8, or 0. The caller's, who clears it.</param>
    int EnrolmentAnswer(nint engine, string id, bool confirmed, nint key);
    int AccountCompleteLogin(nint engine, string callbackUrl, string? cookiesJson);
    int AccountSignOut(nint engine);
    int AccountVerify(nint engine);
    int RootSet(nint engine, string absolutePath);
    int CourseRefresh(nint engine);
    /// <summary>A list of courses is on screen: the engine shows the saved one, checks the folder and refreshes an old list.</summary>
    int CourseSetListVisible(nint engine, bool visible);
    int SettingsSet(nint engine, EngineSetting setting, int value);
    int SettingsSetMoodleSite(nint engine, string site);
    int SettingsSetAgentDownloads(nint engine, string? path);
    int SettingsSetLanguage(nint engine, string language);
    int EngineNotificationsAck(nint engine, long upToId);
    int EngineSyncStart(nint engine, int scope, long courseId);
    int EngineSyncCancel(nint engine);
    int ChoiceResolve(nint engine, string choiceId, int option);
    int RecoveryRetry(nint engine);
    int RecoveryAbandonMoves(nint engine);
    int RootConfirm(nint engine, long confirmationId);
    int OrganizeOpen(nint engine, long courseId, bool restore);
    int OrganizePreview(nint engine, int layout, bool moveEditedFiles);
    int OrganizeBack(nint engine);
    int OrganizeApply(nint engine, long planId);
    int OrganizeClose(nint engine);
    int ModuleFoldersOpen(nint engine, long courseId);
    int ModuleFoldersPreview(nint engine, long moduleId, string? folder);
    int ModuleFoldersApply(nint engine, string planId);
    int ModuleFoldersDeleteRule(nint engine, long moduleId);
    int ModuleFoldersClose(nint engine);
    int CourseSetEnabled(nint engine, long courseId, bool enabled);
    int CourseRenameFolder(nint engine, long courseId, string name);
    int CourseSetColor(nint engine, long courseId, int hue);
    int CourseResetColors(nint engine);
    /// <summary>Off forgets the Polimi session, the lists and the progress; the Watchlist and the added lessons stay. On starts the sign-in.</summary>
    int RecordingsSetEnabled(nint engine, bool enabled);
    int RecordingsSignIn(nint engine);
    /// <summary>The page with the address and the end of the session has appeared: they are read.</summary>
    int RecordingsShowAccount(nint engine);
    /// <summary>Null removes it. InvalidArgument: not a Polimi address. Personal data: never log it.</summary>
    int RecordingsSetEmail(nint engine, string? email);
    /// <summary>Cannot be undone: the host asks first.</summary>
    int RecordingsForgetStudyData(nint engine);
    int RecordingsRetryStudyDeletion(nint engine);
    /// <summary>State while the recordings are on: the session in use is not the one that should be gone.</summary>
    int RecordingsRetrySessionDeletion(nint engine);
    /// <summary>0: all the synced courses. Without <paramref name="force"/> a list younger than five minutes stays.</summary>
    int RecordingsRefresh(nint engine, long courseId, bool force);
    int RecordingsMarkSeen(nint engine, long courseId);
    /// <summary><paramref name="leavesWatchlist"/>: a tick given in the Watchlist also takes the lesson off it.</summary>
    int RecordingsSetDone(nint engine, string lessonId, bool done, bool leavesWatchlist);
    int RecordingsUndoDone(nint engine, string lessonId);
    /// <summary>0: What's New.</summary>
    int NewsMarkSeen(nint engine, long courseId);
    int TimerStart(nint engine, TimerMode mode, int minutes);
    int TimerReplace(nint engine, TimerMode mode, int minutes);
    int TimerPause(nint engine);
    int TimerResume(nint engine);
    int TimerSkip(nint engine);
    int TimerStop(nint engine);
    int TimerRefresh(nint engine);
    int TimerSetPomodoro(nint engine, int studyMinutes, int shortBreakMinutes, int longBreakMinutes, int longBreakEvery);
    int RecordingsSetAllDone(nint engine, long courseId, bool done);
    int RecordingsSetWatchlisted(nint engine, string lessonId, long courseId, bool on);
    /// <summary>0: without a course, in the Watchlist only. Busy: the link is already there.</summary>
    int RecordingsAddLesson(nint engine, string link, string title, long courseId);
    /// <summary>Only a lesson added from a link.</summary>
    int RecordingsDeleteLesson(nint engine, string lessonId);
    int RecordingsFindLink(nint engine, string lessonId);
    /// <summary>The engine finds the stream: <see cref="Model.Playback"/>. 0: the course is not known.</summary>
    int PlaybackOpen(nint engine, string lessonId, long courseId);
    /// <summary>Seconds. What is said of an earlier stream is ignored. Playing is for every few seconds and publishes nothing.</summary>
    int PlaybackReport(nint engine, long streamId, int kind, double position, double duration);
    /// <summary>A negative position: it never started.</summary>
    int PlaybackSetAudio(nint engine, int kind);
    int PlaybackFailed(nint engine, long streamId, int cause, double position);
    int CourseShowFiles(nint engine, long courseId);
    int CourseLoadImage(nint engine, long courseId);
    /// <summary>The bytes go back with <see cref="StringFree"/>.</summary>
    int CourseTakeImage(nint engine, long courseId, out nint bytes, out long count);
    /// <summary>While Home is on screen the engine reads the files of the synced courses, for their paths.</summary>
    int HomeShow(nint engine, bool visible);
    int FileRename(nint engine, long courseId, string fileId, string name, bool extensionConfirmed);
    int FileMove(nint engine, long courseId, string fileId, string folder);
    int FileTrash(nint engine, long courseId, string fileId);
    int FileDownloadAgain(nint engine, long courseId, string fileId);
    int FileUndo(nint engine);
    int FileExcludedUpdateShown(nint engine, string fileId, string revision);
    int EngineHostTick(nint engine);
    int EngineSetNetwork(nint engine, bool reachable, bool metered);
    int EngineSetPower(nint engine, bool lowPower);
    void EngineDestroy(nint engine);
    void StringFree(nint buffer);
}
