using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

internal enum SettingsTab { General, Look, Sync, Lessons, Account, Agents, Advanced }

/// <summary>What an assistant needs on this computer (#985). The command comes with BeepBar: nothing is installed, and PATH stays as it is.</summary>
internal static class AgentSetup
{
    /// <summary>The full path of the command that is next to the app, null without it. Reads the disk: not for the UI thread.</summary>
    public static string? Find(string directory)
    {
        string path = Path.Combine(directory, "beepbar-cli.exe");
        return File.Exists(path) ? path : null;
    }

    /// <summary>As PowerShell runs it: between double quotes it would expand a «$» or a backtick of a folder's name.</summary>
    public static string CommandLine(string path) => $"& \"{path.Replace("`", "``", StringComparison.Ordinal).Replace("$", "`$", StringComparison.Ordinal)}\"";
}

/// <summary>What this computer keeps by itself, without the engine.</summary>
internal sealed record SettingsOptions(LoginItemStatus Login, bool CanChangeLogin, PanelPreferences Panel, ShellTheme Theme, Palette Palette, CustomPalette? Custom = null, PlayerPreferences? Player = null);

/// <param name="CanCheck">False in a development build, which never updates itself, and without WinSparkle.</param>
/// <param name="LastCheck">Null when it never checked.</param>
internal sealed record UpdateStatus(string Version, bool CanCheck, bool IsAutomatic, DateTimeOffset? LastCheck, bool Installs = false);

/// <summary>What the page asks the app for.</summary>
internal sealed class SettingsHost
{
    public required Func<SettingsOptions> Read { get; init; }
    public required Func<bool, LoginItemChange> SetLogin { get; init; }
    public required Action<PanelPreferences> SetPanel { get; init; }
    public required Action<ShellTheme> SetTheme { get; init; }
    public required Action<Palette> SetPalette { get; init; }
    /// <summary>Saves the user's own palette and uses it.</summary>
    public required Action<CustomPalette> SaveCustom { get; init; }
    public required Action<PlayerPreferences> SetPlayer { get; init; }
    public required Action ShowFolder { get; init; }
    /// <summary>Null when the user cancels.</summary>
    public required Func<Task<string?>> PickFolder { get; init; }
    /// <summary>Null when the user cancels.</summary>
    public required Func<Task<string?>> PickAgentDownloads { get; init; }
    public required Action OpenWindowsStartup { get; init; }
    /// <summary>Windows does not show the notifications of BeepBar.</summary>
    public required Func<Task<bool>> NotificationsBlocked { get; init; }
    public required Action OpenWindowsNotifications { get; init; }
    public required Action<MoodleSite> SignIn { get; init; }
    /// <summary>Another university: the page of the one before goes away.</summary>
    public required Action LeaveSignIn { get; init; }
    /// <summary>The page of a course, with the files that are left out.</summary>
    public required Action<long> ShowExcluded { get; init; }
    /// <summary>The page of a course, and «Organizza le cartelle» over it.</summary>
    public required Action<long> Organize { get; init; }
    public required Func<UpdateStatus> Updates { get; init; }
    public required Action CheckForUpdates { get; init; }
    public required Action<bool> SetAutomaticUpdates { get; init; }
    public required Action<bool> SetInstallsUpdates { get; init; }
    /// <summary>The full path of beepbar-cli.exe next to the app, null without it. Looks away from the UI thread.</summary>
    public required Func<Task<string?>> AgentCommand { get; init; }
    /// <summary>False when the clipboard did not take it.</summary>
    public required Func<string, bool> Copy { get; init; }
    /// <summary>The user allowed agents or turned them off: the notice about them is not needed any more.</summary>
    public required Action AgentsChosen { get; init; }
}

/// <param name="Path">Of beepbar-cli.exe, null when it is not there.</param>
internal sealed record SettingsCommand(string? Path);

/// <param name="SignIn">What the button to sign in says, null when there is nothing to sign in to.</param>
/// <param name="Site">Null when this version does not know it.</param>
internal sealed record SettingsAccount(string Platform, string Name, string Detail, AccountState State, bool IsBusy, string? SignIn, bool CanSignOut, MoodleSite? Site);

/// <summary>A course that is synced.</summary>
internal sealed record SettingsCourse(long Id, string ShortName, string Name, long Hue);

/// <param name="Organize">What organizing does, or why it cannot be done now.</param>
/// <param name="Minutes">Between two checks, 0 for never.</param>
/// <param name="Courses">How many are synced, or why the list cannot be read again now.</param>
internal sealed record SettingsSync(int Minutes, bool DataSaver, bool Notifications, bool NotificationsBlocked, string LastSync, string Courses, bool CanRefresh, Values<SettingsCourse> Synced, string Excluded, string Organize, bool CanOrganize);

/// <param name="Detail">When it last checked, or why it never does.</param>
internal sealed record SettingsUpdates(string Version, string Detail, bool CanCheck, bool IsAutomatic, bool Installs);

/// <summary>The recordings of the Polimi: their switch, and the sign-in they need.</summary>
/// <param name="Detail">What the switch is for, or why it cannot be used now.</param>
/// <param name="AccessDetail">The state of the sign-in, or what went wrong with the last one.</param>
internal sealed record SettingsLessons(bool IsOn, bool CanChange, string Detail, SettingsRecordingsAccess Access, string AccessDetail, LectureAudio? Audio, bool Expiring = false);

/// <summary>The address Webex asks for and the study data, under the Polimi sign-in on the tab of the account.</summary>
/// <param name="HasEmail">The row of the address is there only with the recordings on.</param>
/// <param name="Draft">What the field holds: personal data, never logged.</param>
/// <param name="Confirm">The button next to the field, null when there is nothing to confirm or remove.</param>
internal sealed record SettingsPolimi(bool HasEmail, bool CanEdit, string Draft, string Note, string? Confirm, bool CanForget, string ForgetDetail);

/// <summary>What should be gone and is still on this PC, whatever the account is now. Null when nothing is.</summary>
/// <param name="CanRetrySession">Not with the recordings on: the session in use is not the one to delete.</param>
internal sealed record SettingsLeftovers(bool History, bool Session, bool CanRetrySession);

/// <param name="Folder">The courses folder without the user's own one, null when none is chosen.</param>
/// <param name="FolderDetail">Why the last folder was refused, or what the folder is for.</param>
/// <param name="Language">Null while the engine does not say.</param>
/// <param name="Downloads">Where the downloads of the agents go, without the user's own folder. Null while the engine does not say.</param>
/// <param name="Agents">If beepbar-cli.exe may command BeepBar. Null while the engine does not say.</param>
/// <param name="Colours">The synced courses with the colour each one has, only on the tab that shows them.</param>
/// <param name="Lessons">Null for another university, which has no recordings, and while the engine does not say.</param>
/// <param name="Command">Null until the disk has been looked at, and on the other tabs.</param>
/// <param name="Copied">The instructions were just copied.</param>
/// <param name="LoginNeedsWindows">Only Windows can turn it back on: the page leads there.</param>
internal sealed record SettingsPage(SettingsTab Tab, SettingsOptions Options, string? Folder, string? FolderPath, string FolderDetail, string LoginDetail, bool LoginNeedsWindows, SettingsLanguage? Language, SettingsAccount? Account, SettingsSync? Sync, SettingsUpdates? Updates, bool? Agents, Values<SettingsCourse>? Colours, SettingsLessons? Lessons, SettingsPolimi? Polimi = null, long? User = null, string? Downloads = null, string? DownloadsPath = null, SettingsLeftovers? Leftovers = null, SettingsCommand? Command = null, bool Copied = false);

/// <summary>The settings without their controls. UI thread only.</summary>
/// <param name="engine">Null until the engine runs, and with a Core that has none.</param>
/// <param name="home">The user's own folder, which says nothing in a path.</param>
internal sealed class SettingsSession(Func<Engine?> engine, EngineText text, SettingsHost host, string home)
{
    private Action<SettingsPage>? _draw;
    private SettingsPage? _shown;
    public SettingsPage? Shown => _shown;
    public SettingsTab Tab { get; private set; }
    private string? _root, _rootError;
    /// <summary>The last folder the user picked, what its command answered if not OK, and the reason of the engine that was already seen.</summary>
    private string? _picked, _notTaken, _seen;
    private MoodleSite? _site;
    private bool _loginFailed, _signOutHeld, _signInFailed, _picking, _blocked, _refreshHeld, _copied;
    private SettingsCommand? _command;
    /// <summary>A check was asked for, and the engine has published nothing since: the outcome it still has is an older one.</summary>
    private bool _asking;
    /// <summary>The last check was seen on this page: its failure is worth saying. One from before says nothing about now.</summary>
    private bool _verified;
    /// <summary>Why the engine refused the last university or the last check.</summary>
    private int _siteRefused;
    private SyncStatusPhase? _phase;
    /// <summary>The engine's address as last seen, and what the field holds.</summary>
    private string _email = "", _draft = "";
    private bool _emailSent;
    /// <summary>What the engine answered to the address it did not take, else Ok.</summary>
    private int _emailRefusal;
    /// <summary>The account the draft belongs to, and whether it was not confirmed when last seen.</summary>
    private long? _user;
    private bool _unconfirmed;
    private string Text(string key) => text[key];

    /// <summary>This window has the keyboard.</summary>
    public bool IsActive { get; private set; } = true;

    public void Open(Action<SettingsPage> draw)
    {
        (_draw, _shown, _loginFailed, _signOutHeld, _asking, _verified, _siteRefused) = (draw, null, false, false, false, false, Status.Ok); // a sign-in may have failed before the page was there
        _copied = false;
        ForgetPick();
        ForgetDraft();
        _unconfirmed = false;
        ReadRoot();
        Refresh();
        AccountAppeared();
        LookForCommand();
    }

    /// <summary>The page is gone. The open tab stays for the next time.</summary>
    public void Close() => (_draw, _shown) = (null, null);

    public void EngineStarted()
    {
        Published(EngineEventKind.Settings);
        AccountAppeared();
    }

    /// <summary>The engine reads the address and the end of the session only when the page that shows them asks.</summary>
    private void AccountAppeared()
    {
        if (_draw is not null && Tab == SettingsTab.Account) engine()?.ShowRecordingsAccount();
    }

    /// <summary>The engine published something of this <see cref="EngineEventKind"/>.</summary>
    public void Published(int kind)
    {
        if (_draw is null) return;
        if (kind == EngineEventKind.SyncStatus && Tab == SettingsTab.Sync)
        {
            // Published many times in a run: the page only shows whether there is one, and when the last one was.
            if (Read<SyncStatusModel>()?.Phase != _phase) Refresh();
            return;
        }
        // Published for each list that is read: only two pages show anything of theirs.
        if (kind == EngineEventKind.Recordings)
        {
            if (Tab == SettingsTab.Lessons && ReadLessons() != _shown?.Lessons
                || Tab == SettingsTab.Account && (ReadLessons() != _shown?.Lessons || ReadPolimi() != _shown?.Polimi || ReadLeftovers() != _shown?.Leftovers)) Refresh();
            return;
        }
        if (kind is not (EngineEventKind.Settings or EngineEventKind.Courses or EngineEventKind.PendingChoices or EngineEventKind.Account or EngineEventKind.RunEnded)) return;
        if (kind == EngineEventKind.RunEnded)
        {
            _signOutHeld = false;
            if (Read<SyncStatusModel>()?.RecentRuns is [.., { Outcome: SyncStatusRecentRunsItemOutcome.Completed }]) _verified = false; // the site answered after all
        }
        if (kind is EngineEventKind.RunEnded or EngineEventKind.PendingChoices && _notTaken == FolderBusy) _notTaken = null;
        if (kind == EngineEventKind.Account) (_asking, _signInFailed, _siteRefused) = (false, false, Status.Ok);
        if (kind is EngineEventKind.Courses or EngineEventKind.RunEnded)
        {
            _refreshHeld = false;
            if (_siteRefused == Status.Busy) _siteRefused = Status.Ok;
        }
        ReadRoot();
        Refresh();
    }

    /// <summary>The window came to the front: the login item may have changed in Windows meanwhile.</summary>
    public void Activated(bool active)
    {
        IsActive = active;
        if (!active) return;
        _loginFailed = false;
        Refresh();
        AskWindows();
        LookForCommand(); // it may have been reinstalled meanwhile
    }

    public void Show(SettingsTab tab)
    {
        (Tab, _loginFailed, _signOutHeld, _signInFailed, _asking, _verified, _siteRefused, _refreshHeld, _copied) = (tab, false, false, false, false, false, Status.Ok, false, false);
        ForgetPick();
        ForgetDraft();
        _unconfirmed = false;
        Refresh();
        AccountAppeared();
        AskWindows();
        LookForCommand();
    }

    /// <summary>Once each time the tab comes up, and the page is drawn again if the answer is new: nothing waits and nothing polls.</summary>
    private async void LookForCommand()
    {
        if (_draw is null || Tab != SettingsTab.Agents) return;
        var found = new SettingsCommand(await host.AgentCommand());
        if (found == _command) return;
        _command = found;
        Refresh();
    }

    /// <summary>What the user pastes into their assistant (#985), with the command as this computer runs it.</summary>
    public void CopyInstructions()
    {
        if (_command?.Path is not { } path) return;
        _copied = host.Copy(text.Format("AgentsInstructions", AgentSetup.CommandLine(path)));
        Refresh();
    }

    /// <summary>Windows may answer late: the page is drawn before, and again if notifications are blocked.</summary>
    private async void AskWindows()
    {
        if (_draw is null || Tab != SettingsTab.Sync) return;
        bool blocked = await host.NotificationsBlocked();
        if (blocked == _blocked) return;
        _blocked = blocked;
        Refresh();
    }

    public void SetLogin(bool enabled)
    {
        _loginFailed = host.SetLogin(enabled) == LoginItemChange.Failed;
        Refresh();
    }

    /// <summary>The engine publishes it, and the app makes its window again.</summary>
    public void SetLanguage(SettingsLanguage language)
    {
        bool taken = engine()?.SetLanguage(language == SettingsLanguage.It ? "it" : "en") == Status.Ok;
        if (_shown is { } page) _draw?.Invoke(_shown = taken ? page with { Language = language } : page); // as Set below
    }

    public void SetPanel(PanelPreferences panel) => Do(() => host.SetPanel(panel));
    public void SetTheme(ShellTheme theme) => Do(() => host.SetTheme(theme));
    public void SetPalette(Palette palette) => Do(() => host.SetPalette(palette));
    public void SaveCustom(CustomPalette custom) => Do(() => host.SaveCustom(custom));
    public void SetAutomaticUpdates(bool isAutomatic) => Do(() => host.SetAutomaticUpdates(isAutomatic));
    public void SetInstallsUpdates(bool installs) => Do(() => host.SetInstallsUpdates(installs));
    public void CheckForUpdates() => host.CheckForUpdates();
    public void ShowFolder() => host.ShowFolder();

    /// <summary>From the panel too. The engine publishes the folder, or why it cannot be used.</summary>
    public async void ChooseFolder()
    {
        if (_picking) return;
        _picking = true;
        try
        {
            if (await host.PickFolder() is not { } folder) return;
            int status = engine()?.SetRoot(folder) ?? Status.State;
            (_picked, _notTaken) = (folder, status switch { Status.Ok => null, Status.Busy => FolderBusy, _ => FolderUnusable });
            _rootError = _seen = null; // the engine starts over: what it says next is about this folder
        }
        catch (Exception error) when (error is COMException or ArgumentException or UnauthorizedAccessException) // what the dialog of Windows fails with
        {
            Debug.WriteLine(error);
            (_picked, _notTaken) = (null, FolderUnusable);
        }
        finally { _picking = false; }
        Refresh();
    }

    /// <summary>From the panel too, before the page has read anything.</summary>
    public void SignIn()
    {
        (_signInFailed, _verified, _siteRefused) = (false, false, Status.Ok);
        ReadRoot();
        Refresh();
        if (_site is { } site) host.SignIn(site);
        else SignInFailed();
    }

    public IReadOnlyList<MoodleUniversity> Universities => MoodleSites.Of(engine());

    /// <summary>False when the engine keeps the site it has, as it does with an account; otherwise it publishes the new one.</summary>
    public bool ChooseSite(string id)
    {
        if (_site?.Id == id) return true;
        int? status = engine()?.SetMoodleSite(id);
        (_signInFailed, _siteRefused) = (false, status ?? Status.Ok); // without an engine there is no reason to give
        Refresh();
        if (status != Status.Ok) return false;
        host.LeaveSignIn();
        return true;
    }

    /// <summary>The browser did not start, or the engine refused what it brought.</summary>
    public void SignInFailed()
    {
        _signInFailed = true;
        Refresh();
    }

    /// <summary>Asks the site if the sign-in still holds, and reads again one that this launch could not read. The engine publishes the account.</summary>
    public void Verify()
    {
        int? status = engine()?.VerifySignIn();
        (_asking, _signInFailed, _signOutHeld) = (status == Status.Ok, false, false); // the engine publishes the account however it goes
        _siteRefused = status == Status.Busy ? Status.Busy : Status.Ok;
        Refresh();
    }

    /// <summary>The user said yes. The engine publishes the account when it is done.</summary>
    public void SignOut()
    {
        (_signOutHeld, _verified) = (engine()?.SignOut() == Status.Busy, false);
        Refresh();
    }

    public void OpenWindowsStartup() => host.OpenWindowsStartup();
    public void OpenWindowsNotifications() => host.OpenWindowsNotifications();

    /// <param name="minutes">0 turns the automatic sync off and keeps the interval for the next time, as on the Mac.</param>
    public void SetMinutes(int minutes)
    {
        if (minutes <= 0 || Set(EngineSetting.AutoSyncMinutes, minutes, sync => sync)) Set(EngineSetting.AutoSync, minutes > 0 ? 1 : 0, sync => sync with { Minutes = minutes });
    }

    public void SetDataSaver(bool on) => Set(EngineSetting.DataSaver, on ? 1 : 0, sync => sync with { DataSaver = on });
    public void SetNotifications(bool on) => Set(EngineSetting.Notifications, on ? 1 : 0, sync => sync with { Notifications = on, NotificationsBlocked = on && _blocked });

    /// <summary>
    /// The page shows what the engine took at once: SETTINGS comes later, and a second change before it is one from the first.
    /// What the engine refuses is drawn back, because the control already shows it.
    /// </summary>
    private bool Set(EngineSetting setting, int value, Func<SettingsSync, SettingsSync> change)
    {
        bool taken = engine()?.Set(setting, value) == Status.Ok;
        if (_shown is { Sync: { } sync } page) _draw?.Invoke(_shown = taken ? page with { Sync = change(sync) } : page);
        return taken;
    }

    public void SetAgents(bool on)
    {
        bool taken = engine()?.Set(EngineSetting.AgentAccess, on ? 1 : 0) == Status.Ok;
        if (taken) host.AgentsChosen();
        if (_shown is { } page) _draw?.Invoke(_shown = taken ? page with { Agents = on } : page);
    }

    /// <summary>A folder inside the one of the materials is refused by the download, as on the Mac.</summary>
    public async void ChooseDownloads()
    {
        if (_picking) return;
        _picking = true;
        try
        {
            if (await host.PickAgentDownloads() is not { } folder) return;
            bool taken = engine()?.SetAgentDownloads(folder) == Status.Ok;
            if (_shown is { Tab: SettingsTab.Agents } page) _draw?.Invoke(_shown = taken ? page with { Downloads = Short(folder), DownloadsPath = folder } : page);
        }
        catch (Exception error) when (error is COMException or ArgumentException or UnauthorizedAccessException) { Debug.WriteLine(error); } // what the dialog of Windows fails with
        finally { _picking = false; }
    }

    /// <summary>The engine has the last word: it keeps the old colour until Moodle has said whose account this is.</summary>
    public void SetColour(long course, int hue)
    {
        if (_shown?.Colours?.FirstOrDefault(each => each.Id == course) is not { } shown || shown.Hue == hue) return;
        engine()?.SetCourseColor(course, hue);
    }

    public void ResetColours() => engine()?.ResetCourseColors();

    // A menu can stay open while its course is turned off.
    public void ShowExcluded(long course)
    {
        if (IsSynced(course)) host.ShowExcluded(course);
    }

    public void Organize(long course)
    {
        if (_shown?.Sync?.CanOrganize == true && IsSynced(course)) host.Organize(course);
    }

    private bool IsSynced(long course) => _shown?.Sync?.Synced.Any(each => each.Id == course) == true;

    private static Values<SettingsCourse> Synced(CoursesModel? courses) =>
        new((courses?.Courses ?? []).Where(course => course.IsEnabled).Select(course => new SettingsCourse(course.Id, course.ShortName, course.DisplayName, course.HueIndex)));

    public void RefreshCourses()
    {
        _refreshHeld = engine()?.RefreshCourses() != Status.Ok;
        if (_refreshHeld) Refresh();
    }

    private void Do(Action change)
    {
        change();
        Refresh();
    }

    /// <summary>One of the options changed, here or in a menu.</summary>
    public void Refresh()
    {
        if (_draw is null) return;
        var options = host.Read();
        bool needsWindows = options.Login == LoginItemStatus.DisabledInWindows;
        string detail = _loginFailed ? "SettingsLoginFailed" : needsWindows ? "SettingsLoginOffInWindows" : options.CanChangeLogin ? "SettingsLoginDetail" : "SettingsLoginNotInstalled";
        var agents = Tab == SettingsTab.Agents ? Read<SettingsModel>() : null;
        var page = new SettingsPage(Tab, options, _root is { Length: > 0 } root ? Short(root) : null, _root, FolderDetail(), Text(detail), needsWindows, Tab == SettingsTab.General ? Read<SettingsModel>()?.Language : null, Tab == SettingsTab.Account ? ReadAccount() : null, Tab == SettingsTab.Sync ? ReadSync() : null, Tab == SettingsTab.Advanced ? ReadUpdates() : null, agents?.AgentAccess, Tab == SettingsTab.Look ? Synced(Read<CoursesModel>()) : null, Tab is SettingsTab.Lessons or SettingsTab.Account ? ReadLessons() : null, Tab == SettingsTab.Account ? ReadPolimi() : null, Tab == SettingsTab.Account ? UserId : null, agents is null ? null : Short(agents.AgentDownloadsDir), agents?.AgentDownloadsDir, Tab == SettingsTab.Account ? ReadLeftovers() : null, Tab == SettingsTab.Agents ? _command : null, Tab == SettingsTab.Agents && _copied);
        if (page == _shown) return;
        _draw(_shown = page);
    }

    private const string FolderBusy = "another_operation_is_running_on_the_folder_try_a_8fbae6", FolderUnusable = "this_folder_couldn_t_be_used_choose_another_one_cb3b4e";

    private bool PickRefused => _picked is not null && !string.Equals(_picked, _root, StringComparison.OrdinalIgnoreCase);

    /// <summary>The page was left: why a folder was refused has been read. What is wrong with the one in use stays.</summary>
    private void ForgetPick()
    {
        if (PickRefused) _seen = _rootError;
        _picked = _notTaken = null;
    }

    private string FolderDetail() =>
        _notTaken == FolderBusy ? Text(FolderBusy)
        // The row is titled with the folder in use: a refusal names the other one.
        : (_notTaken is { } key ? Text(key) : _rootError != _seen ? _rootError : null) is { Length: > 0 } reason ? PickRefused ? $"{_picked}: {reason}" : reason
        : Text(_root is { Length: > 0 } ? "SettingsFolderDetail" : "beepbar_will_create_a_subfolder_for_each_enabled_09ef28");

    private T? Read<T>() where T : class, IReadModel
    {
        T? model = null;
        try { engine()?.Read(0, out model); }
        catch (JsonException error) { Debug.WriteLine(error); }
        return model;
    }

    private SettingsUpdates ReadUpdates()
    {
        var (version, canCheck, isAutomatic, last, installs) = host.Updates();
        return new(version, !canCheck ? Text("SettingsUpdatesNone") : last is { } at ? text.Format("SettingsUpdatesChecked", text.At(at)) : Text("SettingsUpdatesNever"), canCheck, canCheck && isAutomatic, canCheck && isAutomatic && installs);
    }

    private SettingsSync ReadSync()
    {
        var (settings, courses) = (Read<SettingsModel>(), Read<CoursesModel>());
        _phase = Read<SyncStatusModel>()?.Phase;
        string? held = Read<AccountModel>()?.State != AccountState.Connected ? "sign_in_under_account_to_refresh_courses_7f201d"
            : courses?.RecoveryBlocked == true ? "complete_local_recovery_before_refreshing_course_96ba0a"
            : courses?.IsLoading == true ? "refreshing_courses_af07b7"
            : _phase is SyncStatusPhase.Checking or SyncStatusPhase.Syncing or SyncStatusPhase.Cancelling ? "wait_for_sync_to_finish_before_refreshing_course_e2fa5a" : null;
        int all = courses?.Courses.Length ?? 0, synced = courses?.Courses.Count(course => course.IsEnabled) ?? 0;
        string list = held is not null ? Text(held) : _refreshHeld ? Text(FolderBusy) : courses?.LoadError is { Length: > 0 } error ? error : text.Format("synced_not_turn_a_course_off_or_on_with_a_right_a21455", synced, all - synced);
        string last = Read<TrayModel>()?.LastSyncAt is not { } at ? Text("not_synced_yet_a749df") + "."
            : text.IsToday(at) ? text.Format("last_sync_today_at_7f54b7", text.Clock(at))
            : text.Format("last_sync_on_at_594099", text.ShortDay(text.Local(at).DateTime), text.Clock(at));
        var courseList = Synced(courses);
        string? waits = Read<OrganizeModel>()?.Sheet?.Step == OrganizeSheetStep.Moving ? "wait_for_the_folder_move_to_finish_4020c4"
            : _phase is SyncStatusPhase.Checking or SyncStatusPhase.Syncing or SyncStatusPhase.Cancelling ? "stop_syncing_before_changing_folders_45263a"
            : synced == 0 ? "choose_a_course_to_sync_first_2b34a4"
            : settings?.RootPath is not { Length: > 0 } ? "choose_the_materials_folder_in_general_first_2174d7"
            : courses is { IsLoading: false, RecoveryBlocked: false, RenamingCourseId: null, Freshness: CoursesFreshness.Current } ? null : "wait_for_a_current_course_list_and_for_local_rec_5d9539";
        return new(settings?.AutoSync is { Enabled: true } auto ? (int)auto.IntervalMinutes : 0, settings?.DataSaver == true, settings?.NotificationsEnabled == true,
            settings?.NotificationsEnabled == true && _blocked, $"{last} {Text("SettingsSyncShortcut")}", list, held is null,
            courseList, Text(synced == 0 ? "sync_a_course_first_to_view_its_excluded_files_7838cd" : "SettingsExcludedDetail"), Text(waits ?? "courses_follow_webeeps_sections_you_can_organize_ba3f13"), waits is null);
    }

    public void SetPlayer(PlayerPreferences player) => Do(() => host.SetPlayer(player));

    /// <summary>The engine publishes the settings when it takes it; a refusal turns the switch back.</summary>
    public void SetRecordings(bool on)
    {
        if (engine()?.SetRecordingsEnabled(on) != Status.Ok && _shown is { } page) _draw?.Invoke(page);
    }

    public void SetAudio(AudioKind kind)
    {
        if (engine()?.SetAudio(kind) != Status.Ok && _shown is { } page) _draw?.Invoke(page);
    }

    public void SignInToRecordings() => engine()?.SignInToRecordings();

    private SettingsLessons? ReadLessons()
    {
        if (Read<SettingsModel>() is not { } settings || Universities.With(settings.MoodleSite)?.IsPolimi != true) return null;
        var recordings = settings.Recordings;
        var access = recordings.Access;
        TimeSpan? left = access == SettingsRecordingsAccess.Ready && DateTimeOffset.TryParse(recordings.SessionExpiresAt, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var end) ? end - text.Now : null;
        // A session that has ended is not a good one, whatever the engine still says.
        if (left <= TimeSpan.Zero) access = SettingsRecordingsAccess.NeedsSignIn;
        // Whole days, as on the Mac: a week or less is said.
        int? days = left is { } time && time > TimeSpan.Zero && time.Days <= 7 ? time.Days : null;
        bool canChange = recordings.IsEnabled || Read<AccountModel>()?.State == AccountState.Connected;
        return new(recordings.IsEnabled, canChange, Text(canChange ? "needs_the_polimi_sign_in_see_account_without_it_33b2d4" : "connect_your_webeep_account_first_65f379"), access,
            access switch
            {
                SettingsRecordingsAccess.Ready when days == 0 => Text("SettingsSessionExpiresSoon"),
                SettingsRecordingsAccess.Ready when days is { } n => text.Format(n == 1 ? "SettingsSessionExpiresOne" : "SettingsSessionExpiresOther", n),
                SettingsRecordingsAccess.Ready => Text("connected_726f71"),
                SettingsRecordingsAccess.SigningIn => Text("signing_in_to_polimi_88d6d7"),
                SettingsRecordingsAccess.NeedsSignIn => recordings.SignInProblem is { Length: > 0 } problem ? problem : Text("polimi_sign_in_needed_lessons_stay_but_to_play_t_1bad45"),
                _ => Text("turn_on_show_recorded_lectures_in_lessons_to_sig_bb408e"),
            }, LectureAudio.Of(settings), days is not null);
    }

    private SettingsPolimi? ReadPolimi()
    {
        if (Read<SettingsModel>() is not { } settings || Universities.With(settings.MoodleSite)?.IsPolimi != true) return null;
        var recordings = settings.Recordings;
        // Off with the recordings on: Moodle has not said yet whose account it is, and the engine refuses to read it.
        bool unconfirmed = recordings.Access == SettingsRecordingsAccess.Off;
        if (_unconfirmed && !unconfirmed && _draw is not null) engine()?.ShowRecordingsAccount();
        _unconfirmed = unconfirmed;
        // What was typed for one account is not for the next.
        long? user = UserId;
        if (!recordings.IsEnabled || unconfirmed || user != _user) ForgetDraft();
        _user = user;
        string email = recordings.Email ?? "";
        // What the student is typing is theirs: a new address fills only a field they left alone, or have just confirmed.
        if (email != _email)
        {
            if (_emailSent || _draft == _email) _draft = email;
            (_email, _emailSent) = (email, false);
        }
        bool canEdit = recordings.IsEnabled && !unconfirmed;
        string typed = _draft.Trim();
        bool changed = !string.Equals(typed, email, StringComparison.OrdinalIgnoreCase); // the engine lowercases
        bool invalid = _emailRefusal == Status.InvalidArgument;
        return new(recordings.IsEnabled, canEdit, _draft,
            Text(!canEdit ? "sign_in_to_webeep_again_to_enter_the_address_5e9622"
                : invalid ? "a_polimi_address_is_needed_mail_polimi_it_or_pol_226405"
                : _emailRefusal != Status.Ok ? "operation_failed_try_again_d9a59d"
                : changed ? "SettingsEmailStays" : "to_recognise_the_recordings_courses_161e2b"),
            canEdit && changed && !invalid ? Text(typed.Length == 0 ? "remove_246bfd" : "confirm_da13d2") : null,
            recordings.CanForgetStudyData, Text(recordings.CanForgetStudyData ? "SettingsStudyDataLocal" : "connect_your_webeep_account_first_65f379"));
    }

    private SettingsLeftovers? ReadLeftovers() =>
        Read<SettingsModel>()?.Recordings is { } recordings && (recordings.StudyDeletionFailed || recordings.SessionDeletionFailed)
            ? new(recordings.StudyDeletionFailed, recordings.SessionDeletionFailed, !recordings.IsEnabled) : null;

    /// <summary>The row goes when the engine says that the files are gone.</summary>
    public void RetryStudyDeletion() => engine()?.RetryStudyDeletion();

    public void RetrySessionDeletion() => engine()?.RetrySessionDeletion();

    private long? UserId => Read<AccountModel>()?.UserId;

    /// <summary>A yes is for the account that was asked about: after another one has come in, it does nothing.</summary>
    public Action Guarded(Action yes)
    {
        long? asked = UserId;
        return () => { if (UserId == asked) yes(); };
    }

    private void ForgetDraft() => (_email, _draft, _emailSent, _emailRefusal) = ("", "", false, Status.Ok);

    public void TypeEmail(string typed)
    {
        if (typed == _draft) return;
        (_draft, _emailSent, _emailRefusal) = (typed, false, Status.Ok);
        Refresh();
    }

    /// <summary>The engine says what a Polimi address is. An empty field removes the address.</summary>
    public void ConfirmEmail()
    {
        if (_shown?.Polimi?.Confirm is null) return;
        int status = engine()?.SetRecordingsEmail(_draft.Trim() is { Length: > 0 } address ? address : null) ?? Status.State;
        (_emailSent, _emailRefusal) = (status == Status.Ok, status);
        Refresh();
    }

    /// <summary>The user said yes. Home and Watchlist do not ask for the lists when they appear: they are asked for here.</summary>
    public void ForgetStudyData()
    {
        if (engine() is { } live && live.ForgetStudyData() == Status.Ok) live.RefreshRecordings(0, force: false);
    }

    /// <summary>As on the Mac.</summary>
    private const string CredentialUnreadable = "beepbar_can_t_save_or_read_the_local_credential_3d29dd";

    private SettingsAccount ReadAccount()
    {
        AccountModel? account = null;
        try { engine()?.Read(0, out account); }
        catch (JsonException error) { Debug.WriteLine(error); }
        var state = account?.State ?? AccountState.NotConnected;
        bool verifying = _asking || account?.CredentialCheck == AccountCredentialCheck.Running, busy = account?.IsAuthenticating == true || verifying;
        if (verifying) _verified = true;
        // A failed check never ends a sign-in: something newer did.
        else if (state == AccountState.Expired && _shown?.Account?.State == AccountState.Connected && account!.CredentialCheck == AccountCredentialCheck.Failed) _verified = false;
        // The engine calls it not connected, but the credential is still on this PC and signing out is the way out of it (#829).
        // The next launch reads it again: nothing goes away before the user confirms.
        bool unreadable = state == AccountState.NotConnected && Read<SyncStatusModel>()?.Failure?.Kind == SyncStatusFailureKind.CredentialUnavailable;
        string? outcome = !_verified ? null : account?.CredentialCheck switch
        {
            AccountCredentialCheck.Failed => Text(unreadable ? CredentialUnreadable : "the_platform_couldn_t_be_verified_try_again_late_0d0e99"),
            AccountCredentialCheck.Rejected => Text("sign_in_expired_dd5e20"),
            _ => null,
        };
        string detail = verifying ? Text("verifying_account_836698")
            : busy ? Text("signing_in_d218b2")
            : _signOutHeld ? Text("wait_for_sync_to_finish_before_signing_out_b8e75b")
            : _siteRefused == Status.Busy ? Text("another_operation_is_running_on_the_folder_try_a_8fbae6")
            : _siteRefused == Status.State ? Text(CredentialUnreadable)
            : _signInFailed ? Text("SettingsSignInFailed")
            : outcome is not null ? outcome // newer than the feedback of the last sign-in or sign-out
            : account?.Feedback is { Length: > 0 } feedback ? feedback // always something that went wrong, a sign-out included
            : unreadable ? Text(CredentialUnreadable)
            : Text(state switch { AccountState.Connected => "connected_726f71", AccountState.Expired => "sign_in_expired_dd5e20", _ => "no_account_connected_2b935b" });
        string platform = _site?.Platform ?? "Moodle";
        string name = state == AccountState.NotConnected ? _site?.Name ?? "" : account?.DisplayName is { Length: > 0 } user ? user : platform;
        string? signIn = state switch { AccountState.Connected => null, AccountState.Expired => Text("sign_in_again_3f7896"), _ => Text("sign_in_30c4f4") };
        return new(platform, name, detail, state, busy, signIn, state != AccountState.NotConnected || unreadable, _site);
    }

    private string Short(string path) => path.StartsWith(home + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase) ? path[(home.Length + 1)..] : path;

    private void ReadRoot()
    {
        SettingsModel? model = null;
        CoursesModel? courses = null;
        try { engine()?.Read(0, out model); engine()?.Read(0, out courses); }
        catch (JsonException error) { Debug.WriteLine(error); }
        (_root, _rootError, _site) = (model?.RootPath, courses?.RootError, MoodleSites.Chosen(engine(), model));
        if (_rootError != _seen) _seen = null;
    }
}
