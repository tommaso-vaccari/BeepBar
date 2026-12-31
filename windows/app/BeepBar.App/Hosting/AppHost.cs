using System.ComponentModel;
using System.Diagnostics;
using System.Diagnostics.CodeAnalysis;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Win32;
using Microsoft.Windows.AppLifecycle;
using Microsoft.Windows.Storage.Pickers;
using WinRT.Interop;

namespace BeepBar.App;

/// <summary>The process: one engine, at most one main window, and one way out. UI thread only.</summary>
internal sealed partial class AppHost
{
    private readonly DispatcherQueue _queue = DispatcherQueue.GetForCurrentThread();
    private readonly AppText _strings;
    private readonly CrashMarker _marker = new(Path.Combine(DataDirectory, "running.json"));
    private readonly HostWindow _hostWindow = new();
    private readonly ContrastWatch _contrast;
    private readonly TrayHost _tray;
    private readonly PanelSession _panel;
    private readonly TimerSession _timer;
    private readonly CourseListVisibility _courseList;
    private readonly FolderSession _folder;
    private readonly EnrolmentSession _enrolment;
    private readonly WindowsNotifications _notifications;
    private NotificationDelivery? _delivery;
    private readonly EngineText _texts;
    private ShellPreferences _look;
    private ShellSession? _shell;
    private HomeSession? _home;
    private NewsSession? _news;
    private WatchlistSession? _watchlist;
    private LessonLinks? _links;
    private LectureSession? _lecture;
    private CourseSession? _course;
    private CourseMenuSession? _menus;
    private SettingsSession? _settings;
    /// <summary>The guided tour has opened since BeepBar started.</summary>
    private bool _tourThisLaunch;
    private OrganizeSession? _organize;
    private ModuleFoldersSession? _modules;
    private FrameworkElement? _panelRoot;
    private Action? _recolourPanel;
    private readonly Task<EngineHost?> _engine;
    private SystemSignals? _signals;
    private CliServer? _cli;
    private CliEngine? _commands;
    private MainWindow? _main;
    private OnboardingWindow? _setup;
    private OnboardingSession? _onboarding;
    private SignInWindow? _signIn;
    private RecordingsPage? _recordings;
    private CrashReport? _crash;
    private bool _quitting;
    private bool _relaunch;
    private bool _sessionEnds;
    /// <summary>A window was asked for that cannot be shown before the engine is there.</summary>
    private bool _isWindowDue;
    /// <summary>An update was already put off since BeepBar started: see <see cref="UpdateSchedule.Next"/>.</summary>
    private bool _putOffUpdate;
    /// <summary>The engine refused to start: see <see cref="GiveUp"/>.</summary>
    private bool _isBroken;
    private bool _finished;
    private string? _installer;

    public LaunchAtLogin LaunchAtLogin { get; } = new(Registry.CurrentUser, Environment.ProcessPath!,
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData));

    public static string DataDirectory
    {
        get
        {
#if DEBUG
            // Checks of a built app use a disposable profile.
            if (Environment.GetEnvironmentVariable("BEEPBAR_TEST_APP_DATA_DIR") is { Length: > 0 } test && Path.IsPathFullyQualified(test)) return test;
#endif
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "BeepBar");
        }
    }

    private static string BrowserFolder => Path.Combine(DataDirectory, "WebView2");
    private static string LookFile => Path.Combine(DataDirectory, "look.json");
    private static string Version => typeof(AppHost).Assembly.GetName().Version!.ToString(3);

    public AppHost(Application app, bool background)
    {
        app.DispatcherShutdownMode = DispatcherShutdownMode.OnExplicitShutdown; // closing the window is not quitting
        var now = DateTimeOffset.UtcNow;
        _crash = _marker.Begin(Version, now, now - TimeSpan.FromMilliseconds(Environment.TickCount64));
        app.UnhandledException += (_, e) => _marker.Record(e.Exception);
        AppDomain.CurrentDomain.UnhandledException += (_, e) => { if (e.ExceptionObject is Exception error) _marker.Record(error); };
        // After a crash or a hang only: sign-in and updates start BeepBar themselves. Windows ignores a process younger than 60 s.
        const uint noPatch = 4, noReboot = 8;
        _ = RegisterApplicationRestart(LaunchAtLogin.BackgroundArgument, noPatch | noReboot);

        _hostWindow.CloseRequested += Quit;
        _hostWindow.SessionEnding += EndSession;
        _hostWindow.Resumed += Updater.Resumed;
        _hostWindow.Resumed += () => { if (_engine is { IsCompletedSuccessfully: true, Result: { } engine }) engine.Resumed(); };

        _look = ShellPreferences.Load(LookFile);
        _strings = new AppText(_look.Language ?? AppText.OfWindows);
        _timer = new TimerSession(() => LiveEngine, _strings.GetString, Ring, TimeProvider.System, new DispatcherQueueDispatcher(_queue));
        // The engine sleeps to its next deadline, and that sleep may not count a suspension or a new time of day.
        _hostWindow.Resumed += _timer.ClockMoved;
        _hostWindow.ClockChanged += _timer.ClockMoved;
        _hostWindow.Locked += _timer.SetLocked;
        _tray = new TrayHost(_hostWindow.Handle, _strings.GetString, BuildPanel, OpenWindow, SyncNow, Quit, () => _folder!.MenuLine, () => Perform(new PanelAction(PanelCommand.AnswerFolder))) { KeepInSight = OpenTaskbar, Timer = () => _timer.Tooltip };
        _timer.Changed += _tray.UpdateTip;
        _texts = new EngineText(_strings.GetString, CultureInfo.CurrentCulture, TimeProvider.System);
        Look.Use(_look.Palette, _look.Custom);
        _contrast = new ContrastWatch(_hostWindow, _queue);
        _folder = new FolderSession(() => LiveEngine, _strings.GetString,
            // Not inside the click of a dialog that is closing.
            () => _queue.TryEnqueue(() => Perform(new PanelAction(PanelCommand.ChooseFolder))), () => _queue.TryEnqueue(() => Perform(new PanelAction(PanelCommand.SignInWeBeep))));
        _enrolment = new EnrolmentSession(() => LiveEngine, _strings.GetString, () => _queue.TryEnqueue(AskToEnrol), // not inside the event of a window that closes
            TimeProvider.System, new DispatcherQueueDispatcher(_queue));
        string preferences = Path.Combine(DataDirectory, "panel.json");
        _panel = new PanelSession(() => LiveEngine, new PanelModelBuilder(_strings.GetString, CultureInfo.CurrentCulture, TimeProvider.System),
            () => PanelPreferences.Load(preferences), look => look.Save(preferences), Perform, _tray.Hide, () => _folder.Notice);
        CourseArtwork.Photos = new(() => LiveEngine, CourseArtwork.DecodeAsync, CourseArtwork.Clear);
        _courseList = new CourseListVisibility(() => LiveEngine, CourseArtwork.Photos.Show);
        _tray.PanelShown += shown => _courseList.Show(CourseSurface.TrayPanel, shown);
        _tray.PanelOpening += _panel.Open;
        _tray.PanelClosed += _panel.Close;
        _tray.PanelShown += _timer.SetPanelShown;
        _tray.PanelIdle += ReleaseMemory;
        if (_tray.IsVisible) StartupLog.Reached("startup-to-tray");
        _notifications = new WindowsNotifications(_strings.GetString, target =>
        {
            Program.Launches.Arrived(); // kept like a second launch when BeepBar is ending
            _queue.TryEnqueue(() => Open(target));
        });
        _engine = StartEngineAsync();
        if (!background) OpenWindow();
#if !DEBUG
        // As on the Mac, a development build never updates itself.
        if (_look.InstallsUpdates) Updater.InstallAlone(DecideUpdate);
        Updater.Start(Version, _strings.Language, _look.ChecksForUpdates, (installer, isAlone) => _queue.TryEnqueue(() => Downloaded(installer, isAlone)));
#endif
        if (Environment.CommandLine.Contains(UpdateHelper.FailedArgument, StringComparison.Ordinal))
            _queue.TryEnqueue(DispatcherQueuePriority.Low, () => NativeDialog.Error(_strings.GetString("UpdateFailed")));
        Program.Launches.Listen(() => _queue.TryEnqueue(OpenWindow));
        Task.Run(LaunchAtLogin.ApplyDefault);
        // What a crash or a quit left: named now, so that a browser opened meanwhile keeps its folder.
        if (Directory.Exists(BrowserFolder) && Directory.GetDirectories(BrowserFolder) is { Length: > 0 } left)
            Task.Run(() => Array.ForEach(left, PrivateBrowser.Forget));
    }

    public static bool IsBackground(string? arguments) => arguments?.Contains(LaunchAtLogin.BackgroundArgument, StringComparison.Ordinal) == true;

    public void OpenWindow() => OpenWindow(null);

    /// <param name="page">The page to show; the open one, or Home in a new window, when null.</param>
    /// <param name="then">What else the click asked for, once the window is there. Not when the first run comes in between.</param>
    private void OpenWindow(ShellPage? page, Action? then = null)
    {
        if (_finished) return;
        // There is nothing to show, but the request stays: BeepBar starts again when it ends, and says what is wrong.
        if (_isBroken) return;
        Program.Launches.Handled();
        // The user started BeepBar while it was quitting: start it again once the engine has let go of its files.
        if (_quitting) { _relaunch = true; return; }
        if (_setup is not null) { Front(_setup); return; } // whatever was asked for comes after it
        if (_main is null && !_look.IsSetUp)
        {
            // Only the engine knows whether this is the first run. Once it is over, nothing waits here.
            if (!_engine.IsCompleted) { _isWindowDue = true; OpenWhenReady(page, then); return; }
            _isWindowDue = false;
            var isNeeded = OnboardingSession.IsNeeded(LiveEngine);
            if (isNeeded == true) { OpenOnboarding(); return; }
            if (isNeeded == false) EndOnboarding(); // unknown is asked again the next time
        }
        if (_main is null)
        {
            _main = new MainWindow(BuildView());
            _main.Activated += (_, e) =>
            {
                bool active = e.WindowActivationState != WindowActivationState.Deactivated;
                _news?.Activated(active);
                _watchlist?.Activated(active);
                _lecture?.Activated(active);
                _home?.Activated(active);
                _course?.Activated(active);
                _settings?.Activated(active);
                _enrolment.Activated(active);
            };
            // Minimised counts as gone, as for Home.
            _main.VisibilityChanged += (_, e) => { _home?.Visible(e.Visible); _courseList.Show(CourseSurface.Window, e.Visible); _timer.SetWindowShown(e.Visible); };
            // Without an icon in the notification area nothing would be left to click.
            _main.Closed += (_, _) => { var shell = Shell; _main = null; _courseList.Show(CourseSurface.Window, false); _timer.SetWindowShown(false); shell?.AbandonTour(); _folder.WindowClosed(); CloseSessions(); _enrolment.WindowClosed(); if (_tray.IsVisible) ReleaseMemory(); else Quit(); };
        }
        if (page is { } target) _shell!.Go(target);
        if (page is not null || then is not null) Shell?.EndTour(back: false); // something else was asked for
        Front(_main);
        _courseList.Show(CourseSurface.Window, true);
        _timer.SetWindowShown(true);
        _folder.WindowShown();
        then?.Invoke();
        if (page is null && then is null) OfferTour();
    }

    private ShellView? Shell => _main?.Content as ShellView;

    // ----- The guided tour -----

    /// <summary>
    /// Opens the tour the first time the window does after the first run. After what is already waiting: a question that comes
    /// with the window goes first, and the tour then waits for the next time.
    /// </summary>
    private void OfferTour()
    {
        if (_look is { TourSeen: true } or { IsSetUp: false } || LiveEngine is null || Shell is not { } shell) return;
        if (shell.IsLoaded) Start();
        else shell.Loaded += Loaded;

        void Loaded(object sender, RoutedEventArgs e)
        {
            shell.Loaded -= Loaded;
            Start();
        }

        void Start()
        {
            bool isAsked = _crash is not null; // the crash report opens when the window has loaded
            _queue.TryEnqueue(DispatcherQueuePriority.Low, () =>
            {
                if (!isAsked && !_quitting && !_look.TourSeen && Shell == shell) shell.TryStartTour();
            });
        }
    }

    private TourModel? ReadTour()
    {
        TourModel? tour = null;
        try { LiveEngine?.Read(0, out tour); }
        catch (JsonException error) { Debug.WriteLine(error); }
        return tour;
    }

    private void TourOpened()
    {
        _tourThisLaunch = true;
        _home?.NoticesChanged();
        if (_look.TourSeen) return;
        _look = _look with { TourSeen = true };
        _look.Save(LookFile);
    }

    private void AgentsHandled()
    {
        if (_look.AgentsNoticeSeen) return;
        _look = _look with { AgentsNoticeSeen = true };
        _look.Save(LookFile);
    }

    /// <summary>Never saved. Off shows the palette that is in use, also one chosen in the meantime.</summary>
    private void DemoPalette(bool on) => Paint(!on ? _look.Palette : _look.Palette == Palette.Carta ? Palette.Nitido : Palette.Carta);

    [MemberNotNull(nameof(_shell), nameof(_home), nameof(_watchlist), nameof(_news), nameof(_course), nameof(_settings))]
    private ShellView BuildView()
    {
        _shell = new ShellSession(() => LiveEngine, new ShellModelBuilder(_texts));
        var doubleClick = TimeSpan.FromMilliseconds(new Windows.UI.ViewManagement.UISettings().DoubleClickTime);
        var clicks = new LessonClicks(TimeProvider.System, doubleClick);
        _home = new HomeSession(() => LiveEngine, new HomeBuilder(_texts), _shell.Go, ShowFile, command => Perform(new PanelAction(command)), clicks,
            agents: new(() => _look.TourSeen, () => _tourThisLaunch, () => _look.AgentsNoticeSeen, AgentsHandled));
        if (_main is { Visible: false }) _home.Visible(false); // made again while minimised, which raises no event
        _news = new NewsSession(() => LiveEngine, new NewsBuilder(_texts), _shell.Go, ShowInExplorer, ShowFile,
            (root, path) => Task.Run(() => NewsSession.Look(root, path)), TimeProvider.System, doubleClick);
        _links = new LessonLinks(() => LiveEngine, _texts, Browse, ClipboardText.Copy);
        _watchlist = new WatchlistSession(() => LiveEngine, new WatchlistBuilder(_texts), _shell.Go, _links, clicks);
        var player = new LecturePlayer(_queue);
        _lecture = new LectureSession(() => LiveEngine, new LectureBuilder(_texts), player, new LectureHost
        {
            Go = _shell.Go, OpenBrowser = Browse, ShowFile = ShowFile, Links = _links,
            Read = () => _look.Player ?? new(), Save = SavePlayer,
        }, TimeProvider.System, new DispatcherQueueDispatcher(_queue));
        _course = new CourseSession(() => LiveEngine, new CourseBuilder(_texts, Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)), _shell.Go, ShowFile, _links, _look.Materials, SetMaterialsLayout, clicks);
        _settings = new SettingsSession(() => LiveEngine, _texts, new SettingsHost
        {
            Read = () => new(LaunchAtLogin.Status, LaunchAtLogin.CanChange, _panel.Preferences, _look.Theme, _look.Palette, _look.Custom, _look.Player),
            SetLogin = LaunchAtLogin.SetEnabled, SetPanel = _panel.SetPreferences, SetPlayer = SavePlayer, SetTheme = SetTheme, SetPalette = SetPalette, SaveCustom = custom => { _look = _look with { Custom = custom }; SetPalette(Palette.Custom); }, ShowFolder = OpenFolder,
            OpenWindowsStartup = () => Start(new ProcessStartInfo(LaunchAtLogin.WindowsSettingsUri) { UseShellExecute = true }),
            ShowExcluded = course => { _course.ShowExcluded(course); _shell.Go(ShellPage.Course(course)); }, Organize = course => { _shell.Go(ShellPage.Course(course)); _organize!.Open(course, restore: false); },
            SignIn = SignIn, LeaveSignIn = () => _signIn?.Close(), PickFolder = PickFolder, PickAgentDownloads = () => PickFolder("choose_where_files_downloaded_by_agents_are_save_c4ea28"), NotificationsBlocked = _notifications.BlockedAsync,
            OpenWindowsNotifications = () => Start(new ProcessStartInfo("ms-settings:notifications") { UseShellExecute = true }),
            AgentCommand = () => Task.Run(() => AgentSetup.Find(AppContext.BaseDirectory)), Copy = ClipboardText.TryCopy, AgentsChosen = AgentsHandled,
            Updates = () => new(Version, Updater.IsRunning, _look.ChecksForUpdates, Updater.LastCheck, _look.InstallsUpdates), CheckForUpdates = Updater.Check, SetAutomaticUpdates = SetAutomaticUpdates, SetInstallsUpdates = SetInstallsUpdates,
        }, Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));
        _organize = new OrganizeSession(() => LiveEngine, new OrganizeBuilder(_texts), ShowFile);
        _modules = new ModuleFoldersSession(() => LiveEngine, new OrganizeBuilder(_texts));
        _menus = new CourseMenuSession(() => LiveEngine, _strings.GetString, Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ShowFile, address => Start(new ProcessStartInfo(address) { UseShellExecute = true }));
        var view = new ShellView(_shell, _home, _watchlist, _news, _course, _settings, _organize, _modules, _menus, _folder, _enrolment, _strings.GetString, Perform, _look, SetLayout, _lecture, player.Show)
        {
            HomeTimer = () => new TimerHomeButton(_timer, _strings.GetString),
            SidebarResized = width => { _look = _look with { Sidebar = width }; _look.Save(LookFile); },
            TourHost = new TourHost { Read = ReadTour, Opened = TourOpened, Demo = DemoPalette, AgentsShown = AgentsHandled, OpenTaskbar = OpenTaskbar, Ui = new DispatcherQueueDispatcher(_queue) },
        };
        _shell.Open();
        _organize.Start();
        if (_crash is not null) view.Loaded += OfferCrashReport;
        return view;
    }

    private void SavePlayer(PlayerPreferences player)
    {
        _look = _look with { Player = player };
        _look.Save(LookFile);
    }

    private void CloseSessions()
    {
        _shell?.Close();
        _home?.Close();
        _news?.Close();
        _watchlist?.Close();
        _lecture?.Close();
        _course?.Close();
        _settings?.Close();
        _organize?.Dismiss();
        _modules?.Close();
        (_shell, _home, _watchlist, _news, _course, _settings, _organize, _modules, _menus, _lecture) = (null, null, null, null, null, null, null, null, null, null);
    }

    private static void Front(Window window)
    {
        if (window.AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized } presenter) presenter.Restore();
        window.Activate();
        SetForegroundWindow(WindowNative.GetWindowHandle(window));
    }

    private void AskToEnrol()
    {
        if (_quitting || _enrolment.Dialog is null) return; // while quitting it would start BeepBar again
        OpenWindow();
        Shell?.EndTour(back: true); // the question would wait behind it
        RaiseWindow();
    }

    /// <summary>An agent's <c>recordings play</c> (#595).</summary>
    private void ShowAskedLecture()
    {
        if (_quitting) return;
        OpenWindow(null, () => { if (_lecture?.TakeAsked() is { } page) _shell!.Go(page); });
        RaiseWindow();
    }

    /// <summary>The user is in a terminal, and Windows may leave the focus there: the window comes above it all the same.</summary>
    private void RaiseWindow()
    {
        if (Current?.AppWindow.Presenter is not OverlappedPresenter presenter) return;
        presenter.IsAlwaysOnTop = true;
        presenter.IsAlwaysOnTop = false;
    }

    private async void OpenWhenReady(ShellPage? page, Action? then)
    {
        await Task.WhenAny(_engine);
        _queue.TryEnqueue(() => { if (!_quitting) OpenWindow(page, then); });
    }

    // ----- First run -----

    private void OpenOnboarding()
    {
        _onboarding = new OnboardingSession(() => LiveEngine, (key, values) => values.Length == 0 ? _strings.GetString(key) : _texts.Format(key, values), new OnboardingHost
        {
            PickFolder = PickFolder, HasFiles = HasFiles, SignIn = SignIn, LeaveSignIn = () => _signIn?.Close(),
            // Not inside the click of a button that goes away with its window.
            Done = () => _queue.TryEnqueue(() =>
            {
                if (_quitting) return;
                EndOnboarding();
                var setup = _setup;
                _setup = null;
                OpenWindow(); // first, or closing the last window would end BeepBar
                setup?.Close();
            }),
        }, Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));
        _setup = new OnboardingWindow(new OnboardingView(_onboarding, _strings.GetString) { RequestedTheme = _look.Theme.ToElementTheme() });
        _setup.VisibilityChanged += (_, e) => _courseList.Show(CourseSurface.FirstRun, e.Visible);
        _setup.Closed += (_, _) =>
        {
            _courseList.Show(CourseSurface.FirstRun, false);
            _onboarding?.Close();
            bool isOver = _setup is null;
            (_setup, _onboarding) = (null, null);
            if (isOver) return;
            // As with the main window: without an icon in the notification area nothing would be left to click.
            if (_tray.IsVisible) ReleaseMemory(); else Quit();
        };
        Front(_setup);
        _courseList.Show(CourseSurface.FirstRun, true);
    }

    private void EndOnboarding()
    {
        _look = _look with { IsSetUp = true };
        _look.Save(LookFile);
    }

    /// <summary>Off the UI thread: the folder may be on a drive that is slow to answer.</summary>
    private static Task<bool> HasFiles(string folder) => Task.Run(() =>
    {
        try { return Directory.EnumerateFileSystemEntries(folder).Any(entry => Path.GetFileName(entry) is not "desktop.ini"); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return false; } // the engine says what is wrong with it
    });

    /// <summary>
    /// WinUI stays loaded once a window has been shown: about 80 MB for an app that shows nothing (B2 allows 60). Windows
    /// gets the pages back and returns the ones that are needed at the next click, which costs a few milliseconds.
    /// </summary>
    private void ReleaseMemory() => _queue.TryEnqueue(DispatcherQueuePriority.Low, () =>
    {
        if (Current is null && !_tray.IsPanelOpen && !_quitting) _ = SetProcessWorkingSetSize(-1, -1, -1); // this process, no limits
    });

    private Engine? LiveEngine => !_quitting && _engine is { IsCompletedSuccessfully: true, Result: { } engine } ? engine.Engine : null;

    /// <summary>One sound for each alert of the study timer (#951): the toast's, or a system sound when there is no toast.</summary>
    private async void Ring(StudyTimerAlert alert)
    {
        if (!await _notifications.ShowTimerAsync(alert.Title, alert.Body)) _ = MessageBeep(0x40 /* MB_ICONASTERISK */);
    }

    // A refusal shows up as state, like every outcome of the engine.
    private void SyncNow() => LiveEngine?.SyncAll();

    private FrameworkElement BuildPanel(TrayHost tray)
    {
        var panel = new TrayPanel(_panel, _strings.GetString, _look.Theme.ToElementTheme(), new TimerView(_timer, _strings.GetString, folds: true));
        panel.Redrawn += tray.Resize;
        tray.PanelOpening += panel.Opening;
        _recolourPanel = panel.Recolour;
        return _panelRoot = panel.Root;
    }

    /// <summary>What a click in the panel asks for. False when BeepBar was opened instead of doing it.</summary>
    private bool Perform(PanelAction action)
    {
        switch (action.Command)
        {
            case PanelCommand.Sync: SyncNow(); return true;
            case PanelCommand.Stop: LiveEngine?.CancelSync(); return true;
            case PanelCommand.OpenFolder: OpenFolder(); return true;
            case PanelCommand.Quit: Quit(); return true;
            case PanelCommand.OpenSettings: OpenWindow(new(ShellPageKind.Settings)); return true;
            case PanelCommand.OpenAccount: OpenWindow(new(ShellPageKind.Settings), () => _settings?.Show(SettingsTab.Account)); return true;
            case PanelCommand.OpenAgents: OpenWindow(new(ShellPageKind.Settings), () => _settings?.Show(SettingsTab.Agents)); return true;
            case PanelCommand.RefreshCourses: return LiveEngine?.RefreshCourses() == Status.Ok;
            case PanelCommand.OpenNews: OpenWindow(new(ShellPageKind.News)); return true;
            case PanelCommand.Resolve:
                OpenWindow(new(ShellPageKind.News), () => _news?.Show(NewsTab.Resolve));
                return true;
            case PanelCommand.OpenCourse or PanelCommand.OpenCourseFiles: OpenWindow(ShellPage.Course(action.CourseId)); return true;
            case PanelCommand.OpenApp: OpenWindow(); return true;
            case PanelCommand.Play: OpenWindow(ShellPage.Lesson(action.LessonId!, action.CourseId)); return true;
            case PanelCommand.MarkDone or PanelCommand.Undo:
                int? asked = action.Command == PanelCommand.MarkDone
                    ? LiveEngine?.SetLessonDone(action.LessonId!, true, leavesWatchlist: false) : LiveEngine?.UndoLessonDone(action.LessonId!);
                if (asked == Status.Ok) return true;
                if (action.Command == PanelCommand.MarkDone) OpenWindow(ShellPage.Course(action.CourseId)); // where the user can see why
                return false;
            case PanelCommand.SignInWeBeep:
                OpenWindow(new(ShellPageKind.Settings), () => { _settings?.Show(SettingsTab.Account); _settings?.SignIn(); });
                return true;
            case PanelCommand.ChooseFolder:
                if (_quitting) return false;
                OpenWindow(new(ShellPageKind.Settings), () => { _settings?.Show(SettingsTab.General); _settings?.ChooseFolder(); });
                return true;
            case PanelCommand.AnswerFolder: OpenWindow(null, _folder.Ask); return true;
            case PanelCommand.SignInPolimi:
                if (LiveEngine?.SignInToRecordings() == Status.Ok) return true; // in its own window
                OpenWindow(new(ShellPageKind.Settings), () => _settings?.Show(SettingsTab.Account));
                return false;
            default: OpenWindow(); return false;
        }
    }

    /// <summary>A click on a Windows notification.</summary>
    private void Open(NotificationTarget target)
    {
        if (_quitting) { OpenWindow(); return; }
        switch (target)
        {
            case NotificationTarget.Conflicts: Perform(new PanelAction(PanelCommand.Resolve)); break;
            case NotificationTarget.Activity:
                OpenWindow(new(ShellPageKind.News), () => _news?.Show(NewsTab.All)); // it may have been left on the choices to make
                break;
            case NotificationTarget.Recordings: OpenWindow(new(ShellPageKind.Watchlist)); break;
            case NotificationTarget.SignIn: OpenWindow(new(ShellPageKind.Settings), SignInAgain); break;
            case NotificationTarget.SignInPolimi: OpenWindow(new(ShellPageKind.Watchlist), SignInToPolimiAgain); break;
            default: OpenWindow(new(ShellPageKind.Home)); break;
        }
    }

    private async void SignInAgain()
    {
        _settings?.Show(SettingsTab.Account);
        await Task.WhenAny(_engine); // the click may have started BeepBar
        // An old notification: signed in since then, there is nothing to sign in to.
        if (!_quitting && !IsSignedIn()) _settings?.SignIn();
    }

    /// <summary>The click may have started BeepBar: the sign-in waits until the engine knows whose recordings they are.</summary>
    private bool _wantsPolimi;

    private void SignInToPolimiAgain()
    {
        _wantsPolimi = true;
        SignInToPolimi();
    }

    private void SignInToPolimi()
    {
        if (!_wantsPolimi || _quitting) return;
        SettingsModel? settings = null;
        try { LiveEngine?.Read(0, out settings); }
        catch (JsonException error) { Debug.WriteLine(error); }
        if (settings?.Recordings.Access is null or SettingsRecordingsAccess.Off) return;
        _wantsPolimi = false;
        // Also when it looks signed in: until a list is read nobody knows, and a session that still works opens no window.
        LiveEngine?.SignInToRecordings();
    }

    private bool IsSignedIn()
    {
        AccountModel? account = null;
        try { LiveEngine?.Read(0, out account); }
        catch (JsonException error) { Debug.WriteLine(error); }
        return account?.State == AccountState.Connected;
    }

    /// <summary>What a click in the window asks for.</summary>
    private void Perform(ShellCommand command)
    {
        switch (command)
        {
            case ShellCommand.Sync: SyncNow(); break;
            case ShellCommand.Stop: LiveEngine?.CancelSync(); break;
            case ShellCommand.OpenFolder: OpenFolder(); break;
        }
    }

    /// <summary>One sign-in at a time. The engine takes the address with the token, and publishes the account.</summary>
    private async void SignIn(MoodleSite site)
    {
        if (_quitting || LiveEngine is null) return;
        if (_signIn is not null) { _signIn.Activate(); return; }
        if (!SignInWindow.IsRuntimeInstalled) { await OfferRuntime(); return; }
        _signIn = new SignInWindow(site, Path.Combine(BrowserFolder, Guid.NewGuid().ToString("N")), _strings.GetString, _look.Theme.ToElementTheme(),
            // The engine sends the token to the site it has now, and never may that be another university.
            (address, cookies) =>
            {
                // Leave took the browser away, or the university changed while the cookies were read: this sign-in is nobody's any more.
                if (_quitting || !MoodleSites.IsChosen(LiveEngine, site)) return;
                if (LiveEngine?.CompleteLogin(address, cookies) != Status.Ok) SignInFailed();
            }, SignInFailed);
        _signIn.Closed += (_, _) => _signIn = null;
        _signIn.Activate();
    }

    private void SignInFailed()
    {
        _settings?.SignInFailed();
        _onboarding?.SignInFailed();
    }

    /// <summary>The window the user is in: never both.</summary>
    private Window? Current => (Window?)_setup ?? _main;

    private async Task OfferRuntime()
    {
        if (Current?.Content is not FrameworkElement content) return;
        if (!content.IsLoaded) // the panel has just opened the window
        {
            var loaded = new TaskCompletionSource();
            content.Loaded += (_, _) => loaded.TrySetResult();
            await loaded.Task;
        }
        var dialog = new ContentDialog
        {
            XamlRoot = content.XamlRoot, RequestedTheme = content.ActualTheme, DefaultButton = ContentDialogButton.Primary,
            Title = _strings.GetString("SignInRuntimeTitle"), Content = _strings.GetString("SignInRuntimeBody"),
            PrimaryButtonText = _strings.GetString("SignInRuntimeGet"), CloseButtonText = _strings.GetString("cancel_60cfce"),
        };
        try { if (await dialog.ShowAsync() == ContentDialogResult.Primary) await Windows.System.Launcher.LaunchUriAsync(new Uri(SignInWindow.RuntimeDownload)); }
        catch (COMException error) { Debug.WriteLine(error); SignInFailed(); } // another dialog is open
    }

    private void SetTheme(ShellTheme theme)
    {
        _look = _look with { Theme = theme };
        _look.Save(LookFile);
        Shell?.SettleTour();
        Shell?.ShowTheme(theme);
        if (_panelRoot is { } panel) panel.RequestedTheme = theme.ToElementTheme();
        _settings?.Refresh(); // the View menu changes it too
    }

    /// <summary>The language is the engine's setting: chosen here, or already in its data when the app starts. So is the university, whose platform the texts name.</summary>
    private void FollowLanguage(EngineHost host)
    {
        SettingsModel? settings = null;
        try { host.Engine.Read(0, out settings); }
        catch (JsonException error) { Debug.WriteLine(error); }
        if (settings is null || _quitting) return;
        string language = settings.Language == SettingsLanguage.It ? "it" : "en";
        string platform = EngineText.Platform(settings.MoodleSite);
        bool isSame = language == _strings.Language;
        if (isSame && platform == _strings.Platform) return;
        _strings.Use(language, platform);
        if (isSame)
        {
            host.ReadTray();
            return; // the pages ask for their texts again with the event of the university
        }
        _look = _look with { Language = language };
        _look.Save(LookFile);
        host.ReadTray();
        _recolourPanel?.Invoke();
        _signIn?.Speak();
        if (_main is not null) Rebuild(_main);
    }

    /// <summary>As on the Mac, the window stays and everything in it is made again, on the same page.</summary>
    private void Rebuild(MainWindow window)
    {
        Shell?.EndTour(back: true); // it speaks the other language
        var (page, tab, news, filter) = (_shell!.Page, _settings!.Tab, _news!.Tab, _news.Filter);
        CloseSessions();
        var view = BuildView();
        _shell.Go(page);
        _settings.Show(tab);
        _news.Show(news);
        _news.SetFilter(filter);
        window.Show(view);
        if (page.Kind != ShellPageKind.Settings) return;
        view.Loaded += (_, _) => (Look.Below(view).OfType<Control>().FirstOrDefault(control => AutomationProperties.GetAutomationId(control) == SettingsView.LanguageId))?.Focus(FocusState.Programmatic);
    }

    private void SetAutomaticUpdates(bool isAutomatic)
    {
        _look = _look with { ChecksForUpdates = isAutomatic };
        _look.Save(LookFile);
        Updater.SetAutomatic(isAutomatic);
    }

    /// <summary>It needs the automatic check, as on the Mac.</summary>
    private void SetInstallsUpdates(bool installs)
    {
        _look = _look with { InstallsUpdates = installs, UpdateWaitingSince = null };
        _look.Save(LookFile);
        Updater.InstallAlone(installs ? DecideUpdate : null);
        if (installs && !_look.ChecksForUpdates) SetAutomaticUpdates(true);
    }

    /// <summary>
    /// From the thread of the updater. Remembers a new version before it is tried, since the attempt ends this process, and
    /// before the user is asked: installing without asking ignores what they answer, also «skip this version».
    /// </summary>
    private Task<UpdateStep> DecideUpdate(Version? offered)
    {
        var decided = new TaskCompletionSource<UpdateStep>(TaskCreationOptions.RunContinuationsAsynchronously);
        if (!_queue.TryEnqueue(() => decided.SetResult(UpdateSchedule.OrAsk(() =>
            {
                if (_quitting || _isBroken) return UpdateStep.Later;
                var current = System.Version.Parse(Version);
                var (now, last) = (DateTimeOffset.UtcNow, Updater.LastCheck);
                var step = UpdateSchedule.Next(offered, current, _look.TriedUpdate, IsIdle, IsSeen, UpdateSchedule.WasPutOff(_putOffUpdate, _look.UpdateWaitingSince), UpdateSchedule.IsOverdue(_look.UpdateWaitingSince ?? last, now));
                _putOffUpdate |= step == UpdateStep.Later;
                var look = _look with { UpdateWaitingSince = UpdateSchedule.Since(step, offered, _look.UpdateWaitingSince, last, now) };
                if (step != UpdateStep.Later && offered > current) look = look with { TriedUpdate = offered.ToString() };
                if (look != _look) (_look = look).Save(LookFile);
                return step;
            })))) decided.SetResult(UpdateStep.Later);
        return decided.Task;
    }

    private void Tried(string? version)
    {
        _look = _look with { TriedUpdate = version };
        _look.Save(LookFile);
    }

    private bool IsSeen => Current?.AppWindow.IsVisible == true || _recordings?.Window?.IsVisible == true || _tray.IsPanelOpen;

    /// <summary>Nobody is using BeepBar: no window, no lecture, no sync, no command of an agent. A paused lecture is one somebody means to go on with.</summary>
    private bool IsIdle
    {
        get
        {
            if (IsSeen || _isWindowDue || _signIn is not null || _commands?.IsBusy == true || LiveEngine is not { } engine) return false;
            try
            {
                return engine.Read<SyncStatusModel>(0, out var sync) == Status.Ok && sync!.Phase is not (SyncStatusPhase.Starting or SyncStatusPhase.Checking or SyncStatusPhase.Syncing or SyncStatusPhase.Cancelling)
                    && engine.Read<PlaybackModel>(0, out var lecture) == Status.Ok && lecture!.Playback is null;
            }
            catch (JsonException error) { Debug.WriteLine(error); return false; }
        }
    }

    /// <summary>The download took a while: somebody may have opened BeepBar meanwhile, or turned this off. Then a later check tries again.</summary>
    private void Downloaded(string installer, bool isAlone)
    {
        if (isAlone && !(_look.InstallsUpdates && IsIdle))
        {
            _ = Task.Run(() => UpdateSchedule.Discard(installer));
            if (UpdateSchedule.TriesAgain(_look.UpdateWaitingSince, DateTimeOffset.UtcNow)) Tried(null);
            return;
        }
        // It goes in: what comes after it waits from its own day.
        if (_look.UpdateWaitingSince is not null) (_look = _look with { UpdateWaitingSince = null }).Save(LookFile);
        Install(installer);
    }

    private void SetPalette(Palette palette)
    {
        _look = _look with { Palette = palette };
        _look.Save(LookFile);
        Shell?.SettleTour();
        Paint(palette);
    }

    private void Paint(Palette palette)
    {
        Look.Use(palette, _look.Custom);
        Shell?.Recolour();
        if (_panelRoot is not { } panel) return;
        panel.RequestedTheme = panel.ActualTheme == ElementTheme.Dark ? ElementTheme.Light : ElementTheme.Dark;
        panel.RequestedTheme = _look.Theme.ToElementTheme();
        _recolourPanel?.Invoke();
    }

    private void SetLayout(HomeLayout layout)
    {
        _look = _look with { Home = layout };
        _look.Save(LookFile);
    }

    private void SetMaterialsLayout(CourseFileLayout layout)
    {
        _look = _look with { Materials = layout };
        _look.Save(LookFile);
    }

    private async Task<string?> PickFolder()
    {
        string? path = await PickFolder("choose_the_beepbar_materials_folder_290ef8");
        if (path is not null) _folder.FolderPicked();
        return path;
    }

    private async Task<string?> PickFolder(string title)
    {
        if (_quitting || Current is not { } window) return null; // the panel can still be clicked while it closes
        var picker = new FolderPicker(window.AppWindow.Id) { Title = _strings.GetString(title), CommitButtonText = _strings.GetString("SettingsFolderPick") };
        return (await picker.PickSingleFolderAsync())?.Path is { Length: > 0 } path && !_quitting ? path : null;
    }

    private async void OpenFolder()
    {
        if (_quitting) return; // the panel can still be clicked while it closes
        SettingsModel? settings = null;
        try { LiveEngine?.Read(0, out settings); }
        catch (JsonException error) { Debug.WriteLine(error); }
        if (settings?.RootPath is not { Length: > 0 } root) { OpenWindow(); return; }
        // Off the UI thread: a folder on a network drive that is away takes seconds to answer.
        bool opened = await Task.Run(() => Directory.Exists(root) && Explore($"\"{Path.TrimEndingDirectorySeparator(root)}\""));
        if (!opened && !_quitting) OpenWindow(); // while quitting it would start BeepBar again
    }

    /// <summary>A file marked in its folder, or the courses folder when the file is gone.</summary>
    private async void ShowInExplorer(string file)
    {
        // A name cannot contain a quote, so the path cannot end the argument.
        if (!await Task.Run(() => File.Exists(file) ? Explore($"/select,\"{file}\"") : Directory.Exists(file) && Explore($"\"{file}\""))) OpenFolder();
    }

    /// <summary>A file in the user's own app for it, or marked in its folder when there is none.</summary>
    private async void ShowFile(string file, bool open)
    {
        if (open && await Task.Run(() => File.Exists(file) && Start(new ProcessStartInfo(file) { UseShellExecute = true }))) return;
        ShowInExplorer(file);
    }

    private static void Browse(string address) => Start(new ProcessStartInfo(address) { UseShellExecute = true });

    private static bool Explore(string arguments)
    {
        string explorer = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe");
        return Start(new ProcessStartInfo(explorer, arguments));
    }

    private static void OpenTaskbar() => Start(new ProcessStartInfo("ms-settings:taskbar") { UseShellExecute = true });

    private static bool Start(ProcessStartInfo program)
    {
        try { Process.Start(program)?.Dispose(); }
        catch (Win32Exception error) { Debug.WriteLine(error); return false; } // blocked by a policy, or no app for this file
        return true;
    }

    /// <summary>
    /// The user chose to install a downloaded update, or lets BeepBar do it: quit, then install. As on the Mac, a running sync is cancelled and
    /// given the drain limit to stop; the journal recovers a run that needed longer.
    /// </summary>
    private void Install(string installer)
    {
        if (_quitting) return;
        _installer = installer;
        Quit();
    }

    /// <summary>Like the Mac's menu quit: the window goes at once, the engine winds down, then the process ends.</summary>
    public async void Quit()
    {
        if (_quitting) return;
        _quitting = true;
        // One still to come counts too: after an update BeepBar comes back as the user left it.
        bool hadWindow = _isWindowDue || Current?.AppWindow.IsVisible == true;
        _tray.Hide();
        Shell?.AbandonTour();
        _lecture?.Close(); // the engine keeps the place by itself, but the sound would go on
        // Exit closes it. Closing it here, with the panel made as well, ends in a crash inside WinUI (0xC000027B).
        _signIn?.Leave();
        _recordings?.Leave();
        Current?.AppWindow.Hide();
        if (_delivery is { } delivery) await Task.WhenAny(delivery.StopAsync(), Task.Delay(TimeSpan.FromSeconds(1)));
        try
        {
            if (await _engine.WaitAsync(EngineHost.DrainLimit) is { } engine) await engine.ShutdownAsync();
            _recordings?.Stop();
            // After the engine: it has answered "cancelled" to every command, and these answers still go out.
            if (_cli is not null) await _cli.DisposeAsync();
        }
        catch (TimeoutException) { Debug.WriteLine("The engine is still starting."); }
        // Never inside the click or the window event that asked to quit, and only once WinUI has nothing left to do about the
        // panel just hidden: Exit ran what it still had in the queue, and that ended the process with 0xC000027B.
        finally { _queue.TryEnqueue(DispatcherQueuePriority.Low, () => Finish(hadWindow)); }
    }

    private void EndSession()
    {
        _quitting = true;
        _ = _delivery?.StopAsync();
        _marker.End(); // first: Windows may end the process while the engine winds down
        _commands?.Close(); // before this thread is held
        if (_engine is { IsCompletedSuccessfully: true, Result: { } engine }) engine.ShutdownNow();
        _cli?.DisposeAsync().AsTask().Wait(CliServer.DrainLimit); // nothing in it needs this thread
        (_installer, _sessionEnds) = (null, true); // nothing is installed or started, also when the user opens BeepBar meanwhile
        _queue.TryEnqueue(DispatcherQueuePriority.Low, () => Finish(false)); // the Restart Manager (an update) waits for the process to go; Low as in Quit, which may have just hidden the panel
    }

    private void Finish(bool hadWindow)
    {
        if (_finished) return;
        _finished = true;
        AppInstance.GetCurrent().UnregisterKey(); // from here on a launch starts its own process
        _signals?.Dispose();
        _notifications.Close();
        _tray.Dispose(); // before its window
        _hostWindow.Dispose();
        _marker.End();
        Updater.Stop();
        static void Relaunch(string arguments = "") => Process.Start(Environment.ProcessPath!, arguments)?.Dispose();
        if (_installer is { } installer)
        {
            // The helper starts BeepBar again; a launch from here on starts its own process, which the installer closes.
            if (!UpdateHelper.Start(installer, background: !hadWindow && !_relaunch)) Relaunch(UpdateHelper.FailedArgument);
        }
        else if (_sessionEnds) Program.Launches.Close(() => { });
        else if (Program.Launches.Close(() => Relaunch()) || _relaunch) Relaunch();
        Application.Current.Exit();
    }

    private static IBeepbarNative Native()
    {
#if DEBUG
        // The whole app on the state of a parity board: for checks while the Core has no such data yet (#463).
        if (Environment.GetEnvironmentVariable("BEEPBAR_TEST_FIXTURE") is { Length: > 0 } board) return FixtureNative.Of(board);
#endif
        return new BeepbarNative();
    }

    private async Task<EngineHost?> StartEngineAsync()
    {
        string data = DataDirectory;
        // Used only until the user has chosen a language: the engine's own setting wins.
        string language = AppText.OfWindows;
        string config = JsonSerializer.Serialize(new { schemaVersion = 1, appDataDir = data, logDir = Path.Combine(data, "Logs"), language, channel = "stable" });
        var ui = new DispatcherQueueDispatcher(_queue);
        var (engine, status) = await Task.Run(() => (Engine.Create(Native(), ui, TimeProvider.System, config, out int result), result));
        if (engine is null)
        {
            // Unsupported is a Core without this part of the contract (#463): the shell runs without an engine.
            if (status != Status.Unsupported && !_quitting)
            {
                _isBroken = true;
                // Once this method has returned: the quit at the end waits for it.
                _queue.TryEnqueue(() => GiveUp(status));
            }
            return null;
        }
        var host = new EngineHost(engine, ui, TimeProvider.System);
        if (_quitting) return host;
        _signals = new SystemSignals(ui, host.SetNetwork, host.SetPower);
        _recordings = new RecordingsPage(engine, BrowserFolder, () => _strings.GetString("polimi_sign_in_for_recordings_f6fb3a"));
        _recordings.Start();
        // Null when the pipe's name is taken: BeepBar then runs without the CLI.
        _cli = CliServer.Start(CliWire.PipeName(data), _commands = new CliEngine(host.Engine, ui), TimeProvider.System);
        engine.HostEnrolment(_enrolment.Received, address => EnrolmentSession.WebPage(address) is { } page && Start(new ProcessStartInfo(page) { UseShellExecute = true }));
        host.TrayChanged += _tray.Update;
        FollowLanguage(host);
        host.Published += kind => { if (kind == EngineEventKind.Settings) FollowLanguage(host); }; // before who shows a text
        host.Published += kind => CourseArtwork.Photos?.Published(kind);
        host.Published += _folder.Published; // before the panel, which shows its notice
        host.Published += _panel.Published;
        host.Published += _timer.Published;
        host.Published += kind => _shell?.Published(kind);
        host.Published += kind => _home?.Published(kind);
        host.Published += kind => _links?.Published(kind);
        host.Published += kind => { if (kind is EngineEventKind.Recordings or EngineEventKind.Account) SignInToPolimi(); };
        host.Published += kind => _watchlist?.Published(kind);
        host.Published += kind => _lecture?.Published(kind);
        host.Published += kind => { if (kind == EngineEventKind.PlayerAsked) ShowAskedLecture(); };
        host.Published += kind => _news?.Published(kind);
        host.Published += kind => _course?.Published(kind);
        host.Published += kind => _menus?.Published(kind);
        host.Published += kind => _settings?.Published(kind);
        host.Published += kind => _organize?.Published(kind);
        host.Published += kind => _modules?.Published(kind);
        host.Published += kind => _onboarding?.Published(kind);
        host.ReadTray();
        _delivery = new NotificationDelivery(engine, _notifications.ShowAsync, _notifications.ClearAsync);
        engine.EventReceived += e =>
        {
            if (NotificationDelivery.Concerns(e.Kind)) _ = _delivery.DeliverAsync();
            if (e.Kind == EngineEventKind.Account) _ = _delivery.AccountChangedAsync();
        };
        _ = _delivery.StartAsync();
        // A panel or a window opened before the engine was ready has nothing yet.
        _queue.TryEnqueue(() =>
        {
            _courseList.EngineStarted();
            _folder.Published(EngineEventKind.Settings);
            _panel.Published(EngineEventKind.Settings);
            _timer.EngineStarted(); // an alert of the launch may already be there
            _shell?.EngineStarted();
            _home?.EngineStarted();
            _watchlist?.EngineStarted();
            _lecture?.EngineStarted();
            _news?.EngineStarted();
            _course?.EngineStarted();
            _settings?.EngineStarted();
            _organize?.Start();
            OfferTour(); // the window may have opened before
        });
        return host;
    }

    /// <summary>
    /// The engine refused to start. A later release may be the only cure, and no other check would ever run: this process
    /// ends before the first one is due, and closing the error would close the window of one under way (#865). So the error
    /// first, then a check that asks, whatever the settings say about installing; without the automatic check, only if the
    /// user wants it.
    /// </summary>
    private async void GiveUp(int status)
    {
        if (_quitting) return;
        string error = string.Format(CultureInfo.CurrentCulture, _strings.GetString("EngineStartFailed"), status);
        bool looks = Updater.IsRunning;
        if (looks && !_look.ChecksForUpdates) looks = NativeDialog.Ask($"{error}\n\n{_strings.GetString("check_for_updates_190a52").TrimEnd('…')}?");
        else NativeDialog.Error(error);
        if (looks && !_quitting)
        {
            var (answered, found) = Updater.Offer();
            await UpdateSchedule.Answered(answered, found, Task.Delay(UpdateSchedule.OfferLimit));
        }
        Quit(); // nothing to do if the answer was to install: Downloaded has quit already
    }

    private async void OfferCrashReport(object sender, RoutedEventArgs e)
    {
        var content = (FrameworkElement)sender;
        content.Loaded -= OfferCrashReport;
        if (_crash is not { } crash) return;
        var dialog = new ContentDialog
        {
            XamlRoot = content.XamlRoot,
            RequestedTheme = content.ActualTheme,
            Title = _strings.GetString("CrashReportTitle"),
            Content = _strings.GetString("CrashReportBody"),
            PrimaryButtonText = _strings.GetString("CrashReportOpen"),
            CloseButtonText = _strings.GetString("CrashReportSkip"),
            DefaultButton = ContentDialogButton.Close,
        };
        ContentDialogResult answer;
        try
        {
            var shown = dialog.ShowAsync();
            _crash = null;
            _marker.Offered(); // asked once
            answer = await shown;
        }
        catch (COMException error) // a question about the folder is already open: the next window asks
        {
            System.Diagnostics.Debug.WriteLine(error);
            return;
        }
        if (answer == ContentDialogResult.Primary)
            await Windows.System.Launcher.LaunchUriAsync(CrashMarker.IssueUri(crash, Environment.OSVersion.Version.ToString(), RuntimeInformation.OSArchitecture.ToString()));
    }

    [LibraryImport("kernel32.dll", StringMarshalling = StringMarshalling.Utf16)]
    private static partial int RegisterApplicationRestart(string commandLine, uint flags);

    [LibraryImport("user32.dll")]
    private static partial int MessageBeep(uint type);
    [LibraryImport("kernel32.dll")]
    private static partial int SetProcessWorkingSetSize(nint process, nint minimum, nint maximum);

    [LibraryImport("user32.dll")]
    private static partial int SetForegroundWindow(nint window);
}
