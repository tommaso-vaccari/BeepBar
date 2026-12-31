using System.Runtime.InteropServices;

namespace BeepBar.Core.Interop;

/// <summary>
/// Raw P/Invoke bindings for BeepbarCore.dll, as declared in Sources/BeepbarHeadless/include/BeepbarHeadless.h
/// (contract: docs/windows-c-api.md). Nothing here runs until called: LibraryImport resolves each export on its
/// first call, so a missing symbol surfaces as EntryPointNotFoundException at the call, never at startup.
/// Go through <see cref="IBeepbarNative"/>.
/// </summary>
internal static unsafe partial class NativeMethods
{
    private const string Dll = "BeepbarCore";

    // ----- 0.1 -----
    [LibraryImport(Dll)] internal static partial uint beepbar_abi_version();

    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial nint beepbar_sync_create(string root, string database, string token, long courseId, string courseFolder);
    [LibraryImport(Dll)] internal static partial int beepbar_sync_start(nint handle);
    [LibraryImport(Dll)] internal static partial int beepbar_sync_state(nint handle);
    [LibraryImport(Dll)] internal static partial void beepbar_sync_cancel(nint handle);
    [LibraryImport(Dll)] internal static partial void beepbar_sync_set_observer(nint handle, delegate* unmanaged<nint, int, void> callback, nint context);
    [LibraryImport(Dll)] internal static partial void beepbar_sync_destroy(nint handle);

    // ----- 0.2 -----
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial nint beepbar_engine_create(string configJson, out int status);
    [LibraryImport(Dll)] internal static partial int beepbar_engine_set_observer(nint engine, delegate* unmanaged<nint, int, ulong, void> callback, nint context);
    [LibraryImport(Dll)] internal static partial int beepbar_engine_read(nint engine, int model, long arg, out nint outJson);
    [LibraryImport(Dll)] internal static partial void beepbar_string_free(nint buffer);
    [LibraryImport(Dll)] internal static partial int beepbar_engine_request_shutdown(nint engine);
    [LibraryImport(Dll)] internal static partial void beepbar_engine_destroy(nint engine);

    // ----- 0.3 -----
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_cli_execute(nint engine, string argvJson, delegate* unmanaged<nint, int, nint, void> callback, nint context);
    [LibraryImport(Dll)]
    internal static partial int beepbar_host_set_page(nint engine, delegate* unmanaged<nint, int, ulong, nint, void> callback, nint context);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_host_page_event(nint engine, int what, ulong command, ulong navigation, string? url, int isLoading);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_host_page_answer(nint engine, ulong request, string? text, string? url, int isLoading);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_host_page_decide(nint engine, int question, ulong command, string? url, int value);
    [LibraryImport(Dll)]
    internal static partial int beepbar_host_set_enrolment(nint engine, delegate* unmanaged<nint, nint, void> changed, delegate* unmanaged<nint, nint, int> openPage, nint context);
    // The key is the caller's buffer, not a string: the marshaller would leave a copy behind.
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_enrolment_answer(nint engine, string id, int confirmed, nint key);

    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_account_complete_login(nint engine, string callbackUrl);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_account_complete_login_with_cookies(nint engine, string callbackUrl, string? cookiesJson); // 0.4
    [LibraryImport(Dll)] internal static partial int beepbar_account_sign_out(nint engine);
    [LibraryImport(Dll)] internal static partial int beepbar_account_verify(nint engine);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_root_set(nint engine, string absolutePath);
    [LibraryImport(Dll)] internal static partial int beepbar_course_refresh(nint engine);
    [LibraryImport(Dll)] internal static partial int beepbar_course_set_list_visible(nint engine, int visible);
    [LibraryImport(Dll)] internal static partial int beepbar_course_set_enabled(nint engine, long courseId, int enabled);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_course_rename_folder(nint engine, long courseId, string name);
    [LibraryImport(Dll)] internal static partial int beepbar_engine_sync_start(nint engine, int scope, long courseId);
    [LibraryImport(Dll)] internal static partial int beepbar_engine_sync_cancel(nint engine);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_choice_resolve(nint engine, string choiceId, int option);
    [LibraryImport(Dll)] internal static partial int beepbar_recovery_retry(nint engine);
    [LibraryImport(Dll)] internal static partial int beepbar_recovery_abandon_moves(nint engine);
    [LibraryImport(Dll)] internal static partial int beepbar_root_confirm(nint engine, long confirmationId);
    [LibraryImport(Dll)] internal static partial int beepbar_organize_open(nint engine, long courseId, int restore);
    [LibraryImport(Dll)] internal static partial int beepbar_organize_preview(nint engine, int layout, int moveEditedFiles);
    [LibraryImport(Dll)] internal static partial int beepbar_organize_back(nint engine);
    [LibraryImport(Dll)] internal static partial int beepbar_organize_apply(nint engine, long planId);
    [LibraryImport(Dll)] internal static partial int beepbar_organize_close(nint engine);
    [LibraryImport(Dll)] internal static partial int beepbar_module_folders_open(nint engine, long courseId);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_module_folders_preview(nint engine, long moduleId, string? folder);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_module_folders_apply(nint engine, string planId);
    [LibraryImport(Dll)] internal static partial int beepbar_module_folders_delete_rule(nint engine, long moduleId);
    [LibraryImport(Dll)] internal static partial int beepbar_module_folders_close(nint engine);
    [LibraryImport(Dll)] internal static partial int beepbar_course_set_color(nint engine, long courseId, int hue);
    [LibraryImport(Dll)] internal static partial int beepbar_course_reset_colors(nint engine);
    [LibraryImport(Dll)] internal static partial int beepbar_recordings_set_enabled(nint engine, int enabled);
    [LibraryImport(Dll)] internal static partial int beepbar_recordings_sign_in(nint engine);
    [LibraryImport(Dll)] internal static partial int beepbar_recordings_show_account(nint engine);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)] internal static partial int beepbar_recordings_set_email(nint engine, string? email);
    [LibraryImport(Dll)] internal static partial int beepbar_recordings_forget_study_data(nint engine);
    [LibraryImport(Dll)] internal static partial int beepbar_recordings_retry_study_deletion(nint engine);
    [LibraryImport(Dll)] internal static partial int beepbar_recordings_retry_session_deletion(nint engine);
    [LibraryImport(Dll)] internal static partial int beepbar_recordings_refresh(nint engine, long courseId, int force);
    [LibraryImport(Dll)] internal static partial int beepbar_recordings_mark_seen(nint engine, long courseId);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_recordings_set_done(nint engine, string lessonId, int done, int leavesWatchlist);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_recordings_undo_done(nint engine, string lessonId);
    [LibraryImport(Dll)] internal static partial int beepbar_news_mark_seen(nint engine, long courseId);
    [LibraryImport(Dll)] internal static partial int beepbar_timer_start(nint engine, int mode, int minutes);
    [LibraryImport(Dll)] internal static partial int beepbar_timer_replace(nint engine, int mode, int minutes);
    [LibraryImport(Dll)] internal static partial int beepbar_timer_pause(nint engine);
    [LibraryImport(Dll)] internal static partial int beepbar_timer_resume(nint engine);
    [LibraryImport(Dll)] internal static partial int beepbar_timer_skip(nint engine);
    [LibraryImport(Dll)] internal static partial int beepbar_timer_stop(nint engine);
    [LibraryImport(Dll)] internal static partial int beepbar_timer_refresh(nint engine);
    [LibraryImport(Dll)] internal static partial int beepbar_timer_set_pomodoro(nint engine, int studyMinutes, int shortBreakMinutes, int longBreakMinutes, int longBreakEvery);
    [LibraryImport(Dll)] internal static partial int beepbar_recordings_set_all_done(nint engine, long courseId, int done);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_recordings_set_watchlisted(nint engine, string lessonId, long courseId, int on);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_recordings_add_lesson(nint engine, string link, string title, long courseId);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_recordings_delete_lesson(nint engine, string lessonId);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_recordings_find_link(nint engine, string lessonId);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_playback_open(nint engine, string lessonId, long courseId);
    [LibraryImport(Dll)] internal static partial int beepbar_playback_report(nint engine, long streamId, int kind, double position, double duration);
    [LibraryImport(Dll)] internal static partial int beepbar_playback_set_audio(nint engine, int kind);
    [LibraryImport(Dll)] internal static partial int beepbar_playback_failed(nint engine, long streamId, int cause, double position);
    [LibraryImport(Dll)] internal static partial int beepbar_course_show_files(nint engine, long courseId);
    [LibraryImport(Dll)] internal static partial int beepbar_course_load_image(nint engine, long courseId);
    [LibraryImport(Dll)] internal static partial int beepbar_course_take_image(nint engine, long courseId, out nint outBytes, out long outCount);
    [LibraryImport(Dll)] internal static partial int beepbar_home_show(nint engine, int visible);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_file_rename(nint engine, long courseId, string fileId, string name, int extensionConfirmed);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_file_move(nint engine, long courseId, string fileId, string folder);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_file_trash(nint engine, long courseId, string fileId);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_file_download_again(nint engine, long courseId, string fileId);
    [LibraryImport(Dll)] internal static partial int beepbar_file_undo(nint engine);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_file_excluded_update_shown(nint engine, string fileId, string revision);
    [LibraryImport(Dll)] internal static partial int beepbar_engine_notifications_ack(nint engine, long upToId);

    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_settings_set_language(nint engine, string language);
    [LibraryImport(Dll)] internal static partial int beepbar_settings_set_auto_sync_enabled(nint engine, int enabled);
    [LibraryImport(Dll)] internal static partial int beepbar_settings_set_auto_sync_interval(nint engine, int minutes);
    [LibraryImport(Dll)] internal static partial int beepbar_settings_set_data_saver(nint engine, int enabled);
    [LibraryImport(Dll)] internal static partial int beepbar_settings_set_notifications_enabled(nint engine, int enabled);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_settings_set_moodle_site(nint engine, string site);
    [LibraryImport(Dll)] internal static partial int beepbar_settings_set_onboarding_completed(nint engine, int completed);
    [LibraryImport(Dll)] internal static partial int beepbar_settings_set_agent_access(nint engine, int enabled);
    [LibraryImport(Dll, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int beepbar_settings_set_agent_downloads(nint engine, string? path);

    [LibraryImport(Dll)] internal static partial int beepbar_host_tick(nint engine);
    [LibraryImport(Dll)] internal static partial int beepbar_host_set_network(nint engine, int reachable, int metered);
    [LibraryImport(Dll)] internal static partial int beepbar_host_set_power(nint engine, int lowPower);
}
