using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>What the first run asks the app for.</summary>
internal sealed class OnboardingHost
{
    /// <summary>Null when the user cancels.</summary>
    public required Func<Task<string?>> PickFolder { get; init; }
    /// <summary>Only for a Core that cannot ask about the folder itself.</summary>
    public required Func<string, Task<bool>> HasFiles { get; init; }
    public required Action<MoodleSite> SignIn { get; init; }
    /// <summary>The university changed: a sign-in that is still open belongs to the one before, and so would its token.</summary>
    public required Action LeaveSignIn { get; init; }
    public required Action Done { get; init; }
}

/// <summary>The sign-in of the lecture recordings, which only the Polimi has and which can wait.</summary>
internal sealed record OnboardingRecordings(string Detail, bool IsReady, bool CanSignIn);

/// <param name="Folder">Without the user's own folder in front, null when none is chosen.</param>
/// <param name="FolderProblem">Why the last folder was not taken, or may not be once there is an account.</param>
/// <param name="Confirm">What the button says that answers the question in <paramref name="FolderProblem"/>, null without one.</param>
/// <param name="Site">Null when this version does not know the one that was chosen.</param>
/// <param name="SiteProblem">Why the last choice was not taken.</param>
internal sealed record OnboardingPage(int Step, MoodleSite? Site, bool CanChooseSite, string? Folder, string? FolderProblem, string? Confirm,
    string? SiteProblem, bool IsConnected, bool IsSigningIn, string AccountDetail, string? AccountProblem, OnboardingRecordings? Recordings, SettingsLanguage? Language)
{
    public const int Steps = 3;
    /// <summary>The account can wait, as on the Mac: only the folder is needed.</summary>
    public bool CanContinue => Step == 1 || Folder is not null;
}

/// <summary>The first run without its controls (#480): university, folder, account. UI thread only.</summary>
/// <param name="home">The user's own folder, which says nothing in a path.</param>
internal sealed class OnboardingSession(Func<Engine?> engine, Func<string, object?[], string> text, OnboardingHost host, string home)
{
    private Action<OnboardingPage>? _draw;
    private OnboardingPage? _shown;
    private int _step = 1;
    /// <summary>The last folder the user picked, and why it was not taken when the engine does not say it.</summary>
    private string? _picked, _notTaken;
    /// <summary>A reason that the engine gave for the folder before this one.</summary>
    private string? _old;
    private string? _root, _rootError;
    /// <summary>The folder was taken before the engine could know whose files are in it.</summary>
    private bool _isTooEarly;
    private bool _picking, _signInFailed;
    /// <summary>Why the engine refused the last university.</summary>
    private int _siteRefused;
    /// <summary>What the engine asks or says about the folder.</summary>
    private RootModel? _asked;

    /// <summary>As on the Mac: nobody with a folder is asked again, and it is not remembered as missing if the folder goes away.</summary>
    /// <returns>Null when the engine cannot say.</returns>
    public static bool? IsNeeded(Engine? engine)
    {
        if (Read<SettingsModel>(engine) is not { } settings) return null;
        if (settings.OnboardingCompleted) return false;
        if (settings.RootPath is not { Length: > 0 }) return true;
        // Closed after the folder step (#877): nothing is downloaded that was not asked for. The engine turns automatic sync
        // on when the first run completes and nothing is stored for it, so «off» is stored first. The Mac writes the flag
        // past that rule and stays off. If «off» is not taken, the next time asks again.
        if (!settings.AutoSync.Enabled && engine!.Set(EngineSetting.AutoSync, 0) != Status.Ok) return false;
        engine!.Set(EngineSetting.OnboardingCompleted, 1);
        return false;
    }

    public void Open(Action<OnboardingPage> draw)
    {
        (_draw, _shown) = (draw, null);
        Refresh();
    }

    public void Close() => (_draw, _shown) = (null, null);

    /// <summary>The engine published something of this <see cref="EngineEventKind"/>.</summary>
    public void Published(int kind)
    {
        if (kind == EngineEventKind.Account) (_signInFailed, _siteRefused) = (false, Status.Ok);
        if (kind == EngineEventKind.Courses && _siteRefused == Status.Busy) _siteRefused = Status.Ok;
        if (kind == EngineEventKind.Courses) _old = null; // from here on it speaks of the folder just picked, even with the same words
        // The engine publishes only Recordings for the sign-in of the recordings (running, done, failed), and the row of step 3 shows it.
        if (kind is EngineEventKind.Settings or EngineEventKind.Courses or EngineEventKind.Account or EngineEventKind.Recordings) Refresh();
    }

    public void Back()
    {
        if (_step == 1) return;
        _step--;
        Refresh();
    }

    /// <summary>The next step, or the end of the last one.</summary>
    public void Next()
    {
        if (_shown is not { CanContinue: true }) return;
        if (_step < OnboardingPage.Steps)
        {
            _step++;
            _siteRefused = Status.Ok;
            Refresh();
            return;
        }
        Close(); // a second click does nothing
        // A Core that cannot remember it is no reason to stay: with a folder the first run does not come back.
        engine()?.Set(EngineSetting.OnboardingCompleted, 1);
        host.Done();
    }

    /// <summary>The setting that Settings changes too. False when the engine keeps the language it has.</summary>
    public bool SetLanguage(SettingsLanguage language) =>
        _shown?.Language == language || engine()?.SetLanguage(language == SettingsLanguage.It ? "it" : "en") == Status.Ok;

    public IReadOnlyList<MoodleUniversity> Universities => MoodleSites.Of(engine());

    /// <summary>False when the engine keeps the site it has; otherwise it publishes the new one.</summary>
    public bool ChooseSite(string id)
    {
        if (_shown is not { CanChooseSite: true } page) return false;
        if (page.Site?.Id == id) return true;
        int? status = engine()?.SetMoodleSite(id);
        (_signInFailed, _siteRefused) = (false, status ?? Status.Ok); // without an engine there is no reason to give
        Refresh();
        if (status != Status.Ok) return false;
        host.LeaveSignIn();
        return true;
    }

    /// <summary>The engine publishes the folder, or why it cannot be used.</summary>
    public async void ChooseFolder()
    {
        if (_picking) return;
        _picking = true;
        string? folder;
        try { folder = await host.PickFolder(); }
        catch (Exception error) when (error is COMException or ArgumentException or UnauthorizedAccessException) // what the dialog of Windows fails with
        {
            Debug.WriteLine(error);
            (_picked, _notTaken) = (null, FolderUnusable);
            Refresh();
            return;
        }
        finally { _picking = false; }
        if (folder is null || _draw is null) return;
        int status = engine()?.SetRoot(folder) ?? Status.State;
        (_picked, _old) = (folder, _rootError);
        _notTaken = status switch { Status.Ok => null, Status.Busy => FolderBusy, _ => FolderUnusable };
        Refresh();
        // The engine does not take a folder with files that are not its own, and says nothing (#621). Before the sign-in it
        // takes every folder, and only then finds out.
        bool isTooEarly = _shown?.IsConnected != true;
        if (_asked is not null || status != Status.Ok || !await host.HasFiles(folder) || _picked != folder || _notTaken is not null) return;
        (_notTaken, _isTooEarly) = (FolderHasFiles, isTooEarly);
        Refresh();
    }

    /// <summary>The folder with files in it is the right one.</summary>
    public void ConfirmFolder()
    {
        if (_shown?.Confirm is null || _asked?.Prompt?.ConfirmationId is not { } id) return;
        // An answer that came too late changes nothing: the page shows what is asked now.
        _notTaken = engine()?.ConfirmRoot(id) == Status.Busy ? FolderBusy : null;
        Refresh();
    }

    public void SignIn()
    {
        _signInFailed = false;
        Refresh();
        if (_shown is { IsConnected: false, Site: { } site }) host.SignIn(site);
    }

    /// <summary>The browser did not start, or the engine refused what it brought.</summary>
    public void SignInFailed()
    {
        _signInFailed = true;
        Refresh();
    }

    private string? SiteProblem() => _siteRefused switch
    {
        Status.Busy => T(FolderBusy),
        Status.State => T("beepbar_can_t_save_or_read_the_local_credential_3d29dd"), // as on the Mac: the saved credential cannot be read
        _ => null,
    };

    private const string FolderHasFiles = "OnboardingFolderHasFiles", FolderBusy = "another_operation_is_running_on_the_folder_try_a_8fbae6", FolderUnusable = "this_folder_couldn_t_be_used_choose_another_one_cb3b4e";

    private void Refresh()
    {
        if (_draw is null) return;
        var settings = Read<SettingsModel>(engine());
        var account = Read<AccountModel>(engine());
        (_root, _rootError) = (settings?.RootPath is { Length: > 0 } root ? root : null, Read<CoursesModel>(engine())?.RootError);
        _asked = Read<RootModel>(engine());
        bool connected = account?.State == AccountState.Connected, busy = account?.IsAuthenticating == true;
        var site = MoodleSites.Chosen(engine(), settings);
        var page = new OnboardingPage(_step, site, account?.State is null or AccountState.NotConnected && !busy, _root is null ? null : Short(_root), FolderProblem(),
            _asked?.Prompt is { ConfirmationId: not null } question ? question.Actions.FirstOrDefault(action => action.Kind == RootPromptActionsItemKind.Confirm)?.Title : null, SiteProblem(), connected, busy,
            !connected ? T("needed_to_download_your_materials_598721") : account!.DisplayName is { Length: > 0 } name ? text("connected_as_fff934", [name]) : T("account_connected_ec2ace"),
            connected || busy ? null : _signInFailed ? T("SettingsSignInFailed") : account?.Feedback is { Length: > 0 } feedback ? feedback : null,
            settings is null || site?.IsPolimi != true ? null : Recordings(settings.Recordings, connected), settings?.Language);
        if (page == _shown) return;
        _draw(_shown = page);
    }

    private OnboardingRecordings Recordings(SettingsRecordings recordings, bool connected) => new(recordings.Access switch
    {
        SettingsRecordingsAccess.Ready => T("account_connected_ec2ace"),
        SettingsRecordingsAccess.SigningIn => T("signing_in_to_polimi_88d6d7"),
        SettingsRecordingsAccess.NeedsSignIn => recordings.SignInProblem is { Length: > 0 } problem ? problem : T("polimi_sign_in_needed_b3b265"),
        _ => T("optional_you_can_do_this_later_from_settings_acc_e37eef"),
    }, recordings is { IsEnabled: true, Access: SettingsRecordingsAccess.Ready }, recordings.Access != SettingsRecordingsAccess.SigningIn && (recordings.IsEnabled || connected));

    /// <summary>Turning the recordings on asks for the sign-in too.</summary>
    public void SignInToRecordings()
    {
        if (_shown?.Recordings is not { IsReady: false, CanSignIn: true }) return;
        if (Read<SettingsModel>(engine())?.Recordings.IsEnabled == true) engine()?.SignInToRecordings();
        else engine()?.SetRecordingsEnabled(true);
    }

    private string? FolderProblem()
    {
        string? refused = Refused();
        if (_asked?.Prompt is not { } asked) return refused;
        // The question names its folder, so it can stand under the reason of another one.
        if (asked.ConfirmationId is not null) return refused is null ? asked.Message : $"{refused}\n{asked.Message}";
        return refused ?? $"{asked.Title}. {asked.Message}";
    }

    private string? Refused()
    {
        bool isInUse = _picked is not null && string.Equals(_picked, _root, StringComparison.OrdinalIgnoreCase);
        // At the account only the folder in use matters, not another one that was refused.
        if (_step == OnboardingPage.Steps && _picked is not null && !isInUse) return null;
        if (_notTaken == FolderBusy) return T(FolderBusy);
        string? said = _rootError is { Length: > 0 } error && error != _old ? error : null;
        if (isInUse)
            return said ?? (_notTaken == FolderHasFiles && _isTooEarly ? T(FolderHasFiles) : null);
        string? reason = said ?? (_notTaken is { } key ? T(key) : null);
        return reason is not null && _picked is not null ? $"{_picked}: {reason}" : reason;
    }

    private string T(string key) => text(key, []);
    private string Short(string path) => path.StartsWith(home + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase) ? path[(home.Length + 1)..] : path;

    private static T? Read<T>(Engine? engine) where T : class, IReadModel
    {
        T? model = null;
        try { engine?.Read(0, out model); }
        catch (JsonException error) { Debug.WriteLine(error); }
        return model;
    }
}
