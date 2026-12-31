using System.Runtime.InteropServices;

namespace BeepBar.Core.Interop;

/// <summary>
/// The real DLL. An EntryPointNotFoundException becomes E_UNSUPPORTED (what the 0.2 contract says an unimplemented
/// operation returns), so a missing export never crashes the app.
/// </summary>
public sealed unsafe class BeepbarNative : IBeepbarNative
{
    public uint AbiVersion() => NativeMethods.beepbar_abi_version();

    public nint EngineCreate(string configJson, out int status)
    {
        try { return NativeMethods.beepbar_engine_create(configJson, out status); }
        catch (EntryPointNotFoundException) { status = Status.Unsupported; return 0; }
    }

    public int EngineSetObserver(nint engine, delegate* unmanaged<nint, int, ulong, void> callback, nint context)
        => Guard(() => NativeMethods.beepbar_engine_set_observer(engine, callback, context));

    public int EngineRead(nint engine, int model, long arg, out nint json)
    {
        try { return NativeMethods.beepbar_engine_read(engine, model, arg, out json); }
        catch (EntryPointNotFoundException) { json = 0; return Status.Unsupported; }
    }

    public int EngineRequestShutdown(nint engine) => Guard(() => NativeMethods.beepbar_engine_request_shutdown(engine));

    public int CliExecute(nint engine, string argumentsJson, delegate* unmanaged<nint, int, nint, void> callback, nint context)
    {
        try { return NativeMethods.beepbar_cli_execute(engine, argumentsJson, callback, context); }
        catch (EntryPointNotFoundException) { return Status.Unsupported; }
    }

    public int HostSetPage(nint engine, delegate* unmanaged<nint, int, ulong, nint, void> callback, nint context)
        => Guard(() => NativeMethods.beepbar_host_set_page(engine, callback, context));
    public int HostPageEvent(nint engine, int what, ulong command, ulong navigation, string? url, bool isLoading)
        => Guard(() => NativeMethods.beepbar_host_page_event(engine, what, command, navigation, url, isLoading ? 1 : 0));
    public int HostPageAnswer(nint engine, ulong request, string? text, string? url, bool isLoading)
        => Guard(() => NativeMethods.beepbar_host_page_answer(engine, request, text, url, isLoading ? 1 : 0));
    public int HostPageDecide(nint engine, int question, ulong command, string? url, int value)
        => Guard(() => NativeMethods.beepbar_host_page_decide(engine, question, command, url, value));
    public int HostSetEnrolment(nint engine, delegate* unmanaged<nint, nint, void> changed, delegate* unmanaged<nint, nint, int> openPage, nint context)
        => Guard(() => NativeMethods.beepbar_host_set_enrolment(engine, changed, openPage, context));
    public int EnrolmentAnswer(nint engine, string id, bool confirmed, nint key)
        => Guard(() => NativeMethods.beepbar_enrolment_answer(engine, id, confirmed ? 1 : 0, key));

    public int AccountCompleteLogin(nint engine, string callbackUrl, string? cookiesJson) => Guard(() => cookiesJson is null
        ? NativeMethods.beepbar_account_complete_login(engine, callbackUrl)
        : NativeMethods.beepbar_account_complete_login_with_cookies(engine, callbackUrl, cookiesJson));
    public int AccountSignOut(nint engine) => Guard(() => NativeMethods.beepbar_account_sign_out(engine));
    public int AccountVerify(nint engine) => Guard(() => NativeMethods.beepbar_account_verify(engine));
    public int RootSet(nint engine, string absolutePath) => Guard(() => NativeMethods.beepbar_root_set(engine, absolutePath));
    public int CourseRefresh(nint engine) => Guard(() => NativeMethods.beepbar_course_refresh(engine));
    public int CourseSetListVisible(nint engine, bool visible) => Guard(() => NativeMethods.beepbar_course_set_list_visible(engine, visible ? 1 : 0));
    public int SettingsSet(nint engine, EngineSetting setting, int value) => Guard(() => setting switch
    {
        EngineSetting.AutoSync => NativeMethods.beepbar_settings_set_auto_sync_enabled(engine, value),
        EngineSetting.AutoSyncMinutes => NativeMethods.beepbar_settings_set_auto_sync_interval(engine, value),
        EngineSetting.DataSaver => NativeMethods.beepbar_settings_set_data_saver(engine, value),
        EngineSetting.Notifications => NativeMethods.beepbar_settings_set_notifications_enabled(engine, value),
        EngineSetting.OnboardingCompleted => NativeMethods.beepbar_settings_set_onboarding_completed(engine, value),
        EngineSetting.AgentAccess => NativeMethods.beepbar_settings_set_agent_access(engine, value),
        _ => Status.InvalidArgument,
    });
    public int SettingsSetMoodleSite(nint engine, string site) => Guard(() => NativeMethods.beepbar_settings_set_moodle_site(engine, site));
    public int SettingsSetAgentDownloads(nint engine, string? path) => Guard(() => NativeMethods.beepbar_settings_set_agent_downloads(engine, path));
    public int SettingsSetLanguage(nint engine, string language) => Guard(() => NativeMethods.beepbar_settings_set_language(engine, language));
    public int EngineNotificationsAck(nint engine, long upToId) => Guard(() => NativeMethods.beepbar_engine_notifications_ack(engine, upToId));
    public int EngineSyncStart(nint engine, int scope, long courseId) => Guard(() => NativeMethods.beepbar_engine_sync_start(engine, scope, courseId));
    public int EngineSyncCancel(nint engine) => Guard(() => NativeMethods.beepbar_engine_sync_cancel(engine));
    public int ChoiceResolve(nint engine, string choiceId, int option) => Guard(() => NativeMethods.beepbar_choice_resolve(engine, choiceId, option));
    public int RecoveryRetry(nint engine) => Guard(() => NativeMethods.beepbar_recovery_retry(engine));
    public int RecoveryAbandonMoves(nint engine) => Guard(() => NativeMethods.beepbar_recovery_abandon_moves(engine));
    public int RootConfirm(nint engine, long confirmationId) => Guard(() => NativeMethods.beepbar_root_confirm(engine, confirmationId));
    public int OrganizeOpen(nint engine, long courseId, bool restore) => Guard(() => NativeMethods.beepbar_organize_open(engine, courseId, restore ? 1 : 0));
    public int OrganizePreview(nint engine, int layout, bool moveEditedFiles) => Guard(() => NativeMethods.beepbar_organize_preview(engine, layout, moveEditedFiles ? 1 : 0));
    public int OrganizeBack(nint engine) => Guard(() => NativeMethods.beepbar_organize_back(engine));
    public int OrganizeApply(nint engine, long planId) => Guard(() => NativeMethods.beepbar_organize_apply(engine, planId));
    public int OrganizeClose(nint engine) => Guard(() => NativeMethods.beepbar_organize_close(engine));
    public int ModuleFoldersOpen(nint engine, long courseId) => Guard(() => NativeMethods.beepbar_module_folders_open(engine, courseId));
    public int ModuleFoldersPreview(nint engine, long moduleId, string? folder) => Guard(() => NativeMethods.beepbar_module_folders_preview(engine, moduleId, folder));
    public int ModuleFoldersApply(nint engine, string planId) => Guard(() => NativeMethods.beepbar_module_folders_apply(engine, planId));
    public int ModuleFoldersDeleteRule(nint engine, long moduleId) => Guard(() => NativeMethods.beepbar_module_folders_delete_rule(engine, moduleId));
    public int ModuleFoldersClose(nint engine) => Guard(() => NativeMethods.beepbar_module_folders_close(engine));
    public int CourseSetEnabled(nint engine, long courseId, bool enabled) => Guard(() => NativeMethods.beepbar_course_set_enabled(engine, courseId, enabled ? 1 : 0));
    public int CourseRenameFolder(nint engine, long courseId, string name) => Guard(() => NativeMethods.beepbar_course_rename_folder(engine, courseId, name));
    public int CourseSetColor(nint engine, long courseId, int hue) => Guard(() => NativeMethods.beepbar_course_set_color(engine, courseId, hue));
    public int CourseResetColors(nint engine) => Guard(() => NativeMethods.beepbar_course_reset_colors(engine));
    public int RecordingsSetEnabled(nint engine, bool enabled) => Guard(() => NativeMethods.beepbar_recordings_set_enabled(engine, enabled ? 1 : 0));
    public int RecordingsSignIn(nint engine) => Guard(() => NativeMethods.beepbar_recordings_sign_in(engine));
    public int RecordingsShowAccount(nint engine) => Guard(() => NativeMethods.beepbar_recordings_show_account(engine));
    public int RecordingsSetEmail(nint engine, string? email) => Guard(() => NativeMethods.beepbar_recordings_set_email(engine, email));
    public int RecordingsForgetStudyData(nint engine) => Guard(() => NativeMethods.beepbar_recordings_forget_study_data(engine));
    public int RecordingsRetryStudyDeletion(nint engine) => Guard(() => NativeMethods.beepbar_recordings_retry_study_deletion(engine));
    public int RecordingsRetrySessionDeletion(nint engine) => Guard(() => NativeMethods.beepbar_recordings_retry_session_deletion(engine));
    public int RecordingsRefresh(nint engine, long courseId, bool force) => Guard(() => NativeMethods.beepbar_recordings_refresh(engine, courseId, force ? 1 : 0));
    public int RecordingsUndoDone(nint engine, string lessonId) => Guard(() => NativeMethods.beepbar_recordings_undo_done(engine, lessonId));
    public int NewsMarkSeen(nint engine, long courseId) => Guard(() => NativeMethods.beepbar_news_mark_seen(engine, courseId));
    public int TimerStart(nint engine, TimerMode mode, int minutes) => Guard(() => NativeMethods.beepbar_timer_start(engine, (int)mode, minutes));
    public int TimerReplace(nint engine, TimerMode mode, int minutes) => Guard(() => NativeMethods.beepbar_timer_replace(engine, (int)mode, minutes));
    public int TimerPause(nint engine) => Guard(() => NativeMethods.beepbar_timer_pause(engine));
    public int TimerResume(nint engine) => Guard(() => NativeMethods.beepbar_timer_resume(engine));
    public int TimerSkip(nint engine) => Guard(() => NativeMethods.beepbar_timer_skip(engine));
    public int TimerStop(nint engine) => Guard(() => NativeMethods.beepbar_timer_stop(engine));
    public int TimerRefresh(nint engine) => Guard(() => NativeMethods.beepbar_timer_refresh(engine));
    public int TimerSetPomodoro(nint engine, int studyMinutes, int shortBreakMinutes, int longBreakMinutes, int longBreakEvery) =>
        Guard(() => NativeMethods.beepbar_timer_set_pomodoro(engine, studyMinutes, shortBreakMinutes, longBreakMinutes, longBreakEvery));
    public int RecordingsMarkSeen(nint engine, long courseId) => Guard(() => NativeMethods.beepbar_recordings_mark_seen(engine, courseId));
    public int RecordingsSetDone(nint engine, string lessonId, bool done, bool leavesWatchlist) => Guard(() => NativeMethods.beepbar_recordings_set_done(engine, lessonId, done ? 1 : 0, leavesWatchlist ? 1 : 0));
    public int RecordingsSetAllDone(nint engine, long courseId, bool done) => Guard(() => NativeMethods.beepbar_recordings_set_all_done(engine, courseId, done ? 1 : 0));
    public int RecordingsSetWatchlisted(nint engine, string lessonId, long courseId, bool on) => Guard(() => NativeMethods.beepbar_recordings_set_watchlisted(engine, lessonId, courseId, on ? 1 : 0));
    public int RecordingsAddLesson(nint engine, string link, string title, long courseId) => Guard(() => NativeMethods.beepbar_recordings_add_lesson(engine, link, title, courseId));
    public int RecordingsDeleteLesson(nint engine, string lessonId) => Guard(() => NativeMethods.beepbar_recordings_delete_lesson(engine, lessonId));
    public int RecordingsFindLink(nint engine, string lessonId) => Guard(() => NativeMethods.beepbar_recordings_find_link(engine, lessonId));
    public int PlaybackOpen(nint engine, string lessonId, long courseId) => Guard(() => NativeMethods.beepbar_playback_open(engine, lessonId, courseId));
    public int PlaybackReport(nint engine, long streamId, int kind, double position, double duration) => Guard(() => NativeMethods.beepbar_playback_report(engine, streamId, kind, position, duration));
    public int PlaybackSetAudio(nint engine, int kind) => Guard(() => NativeMethods.beepbar_playback_set_audio(engine, kind));
    public int PlaybackFailed(nint engine, long streamId, int cause, double position) => Guard(() => NativeMethods.beepbar_playback_failed(engine, streamId, cause, position));
    public int CourseShowFiles(nint engine, long courseId) => Guard(() => NativeMethods.beepbar_course_show_files(engine, courseId));
    public int CourseLoadImage(nint engine, long courseId) => Guard(() => NativeMethods.beepbar_course_load_image(engine, courseId));

    public int CourseTakeImage(nint engine, long courseId, out nint bytes, out long count)
    {
        try { return NativeMethods.beepbar_course_take_image(engine, courseId, out bytes, out count); }
        catch (EntryPointNotFoundException) { (bytes, count) = (0, 0); return Status.Unsupported; }
    }

    public int HomeShow(nint engine, bool visible) => Guard(() => NativeMethods.beepbar_home_show(engine, visible ? 1 : 0));
    public int FileRename(nint engine, long courseId, string fileId, string name, bool extensionConfirmed) => Guard(() => NativeMethods.beepbar_file_rename(engine, courseId, fileId, name, extensionConfirmed ? 1 : 0));
    public int FileMove(nint engine, long courseId, string fileId, string folder) => Guard(() => NativeMethods.beepbar_file_move(engine, courseId, fileId, folder));
    public int FileTrash(nint engine, long courseId, string fileId) => Guard(() => NativeMethods.beepbar_file_trash(engine, courseId, fileId));
    public int FileDownloadAgain(nint engine, long courseId, string fileId) => Guard(() => NativeMethods.beepbar_file_download_again(engine, courseId, fileId));
    public int FileUndo(nint engine) => Guard(() => NativeMethods.beepbar_file_undo(engine));
    public int FileExcludedUpdateShown(nint engine, string fileId, string revision) => Guard(() => NativeMethods.beepbar_file_excluded_update_shown(engine, fileId, revision));
    public int EngineHostTick(nint engine) => Guard(() => NativeMethods.beepbar_host_tick(engine));
    public int EngineSetNetwork(nint engine, bool reachable, bool metered)
        => Guard(() => NativeMethods.beepbar_host_set_network(engine, reachable ? 1 : 0, metered ? 1 : 0));
    public int EngineSetPower(nint engine, bool lowPower) => Guard(() => NativeMethods.beepbar_host_set_power(engine, lowPower ? 1 : 0));

    public void EngineDestroy(nint engine)
    {
        try { NativeMethods.beepbar_engine_destroy(engine); } catch (EntryPointNotFoundException) { }
    }

    public void StringFree(nint buffer)
    {
        try { NativeMethods.beepbar_string_free(buffer); } catch (EntryPointNotFoundException) { }
    }

    private static int Guard(Func<int> call)
    {
        try { return call(); } catch (EntryPointNotFoundException) { return Status.Unsupported; }
    }
}
