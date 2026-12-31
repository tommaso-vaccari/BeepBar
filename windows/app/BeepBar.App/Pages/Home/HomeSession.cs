using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>Home without its controls: reads the engine while the page is open and passes the clicks on. UI thread only.</summary>
/// <param name="engine">Null until the engine runs, and with a Core that has none.</param>
/// <param name="show">Opens a file, given by its full path, or shows it in Explorer.</param>
/// <param name="perform">Does what the button of a notice says, as in the tray panel.</param>
/// <param name="make">Makes a page away from the UI thread (#858).</param>
internal sealed partial class HomeSession(Func<Engine?> engine, HomeBuilder builder, Action<ShellPage> go, Action<string, bool> show, Action<PanelCommand> perform, LessonClicks? clicks = null, Func<Func<HomePage>, Task<HomePage>>? make = null,
    TimeProvider? time = null, IUiDispatcher? ui = null)
{
    private static readonly HomePage.Source Nothing = new(null, null, null, null, null);

    private HomePage.Source _source = Nothing;
    private Action<HomePage>? _draw;
    private HomePage? _shown;
    private HomeToast? _toast;
    private readonly TickWatch _ticks = new();
    /// <summary>What to say once the lesson that was clicked last is saved.</summary>
    private (string Lesson, HomeToast Done)? _clicked;
    /// <summary>The message is about a tick: <see cref="_ticks"/> may change it or take it away.</summary>
    private bool _isTickToast;
    /// <summary>TICKS.since as read with <see cref="_source"/>.</summary>
    private long _since;
    /// <summary>A page is being made, and since then something changed.</summary>
    private bool _isMaking, _isStale;
    private bool _isVisible = true;
    /// <summary>What the engine knows.</summary>
    private bool _told;
    private readonly LessonLists _lessons = new();
    /// <summary>The next midnight, while the page can be seen: «oggi» and «questa settimana» change there (#918 A11-F05).</summary>
    private ITimer? _midnight;
    private DateTime _day;

    /// <summary>What is on screen.</summary>
    public HomePage? Page => _shown;

    public HomeLayout Layout
    {
        get;
        set
        {
            if (field == value) return;
            field = value;
            Refresh();
        }
    }

    /// <param name="draw">Gets the page now and whenever it changes, until <see cref="Close"/>.</param>
    public void Open(Action<HomePage> draw)
    {
        (_draw, _shown) = (draw, null);
        _lessons.Forget();
        ForgetTicks(); // also when the engine started again
        Tell(_isVisible);
        ReadAll();
        AskForLessons();
        _isStale = true;
        Draw(builder.Build(_source, Layout)); // here: there is nothing else to show meanwhile
        _ticks.Drawn(_since);
        _day = default;
        WatchMidnight();
    }

    /// <summary>False while the window is minimised: the engine then reads no files for the page.</summary>
    public void Visible(bool visible)
    {
        _isVisible = visible;
        Tell(visible && _draw is not null);
        AskForLessons(); // what came up while nobody was looking
        WatchMidnight();
    }

    /// <summary>The computer woke up: a timer stands still while it sleeps.</summary>
    public void Resumed() => WatchMidnight();

    /// <summary>Reads again if the day changed since the last look, and waits for the next one. Nothing waits for a page nobody sees.</summary>
    private void WatchMidnight()
    {
        _midnight?.Dispose();
        _midnight = null;
        if (time is null || ui is null || _draw is null || !_isVisible) return;
        var now = time.GetLocalNow();
        var tomorrow = now.Date.AddDays(1);
        bool isNewDay = _day != default && _day != now.Date;
        _day = now.Date;
        if (isNewDay)
        {
            ReadAll();
            KeepRows();
            Refresh();
        }
        // Its own offset: the night the clocks change is an hour longer or shorter.
        var wait = new DateTimeOffset(tomorrow, time.LocalTimeZone.GetUtcOffset(tomorrow)) - now;
        ITimer? timer = null;
        timer = time.CreateTimer(_ => ui.TryEnqueue(() => { if (ReferenceEquals(timer, _midnight)) WatchMidnight(); }), null, wait > TimeSpan.Zero ? wait : TimeSpan.FromSeconds(1), Timeout.InfiniteTimeSpan);
        _midnight = timer;
    }

    private void Tell(bool shown)
    {
        if (shown != _told && engine()?.ShowHome(shown) is not null) _told = shown;
    }

    public void Close()
    {
        _midnight?.Dispose();
        _midnight = null;
        Tell(false);
        ForgetFiles();
        ForgetTicks();
        (_draw, _source, _shown, _toast) = (null, Nothing, null, null);
        _lessons.Forget();
    }

    /// <summary>The engine started after the page opened.</summary>
    public void EngineStarted()
    {
        if (_draw is { } draw) Open(draw);
    }

    /// <summary>The window came to the front: «oggi» may be another day by now.</summary>
    public void Activated(bool active)
    {
        IsActive = active;
        if (!active) return;
        ShowFilesAsTheyAre();
        Refresh();
    }

    /// <summary>False while another window has the keyboard, which a redraw must not take.</summary>
    public bool IsActive { get; private set; } = true;

    /// <summary>The engine published something of this <see cref="EngineEventKind"/>.</summary>
    public void Published(int kind)
    {
        if (_draw is null) return;
        switch (kind)
        {
            // The progress of a sync arrives ten times a second; what it brings comes with the end of the run.
            case EngineEventKind.SyncStatus:
                var (before, tray) = (_source.Tray, Read<TrayModel>());
                if (before?.ShellState == tray?.ShellState && before?.LastSyncAt == tray?.LastSyncAt) return;
                // HOME too: the new files are emptied when a sync starts and filled when it ends, as on the Mac (#918 A14-F05).
                _source = _source with { Tray = tray, Home = Read<HomeModel>() };
                KeepRows();
                break;
            // Signing out forgets the courses and publishes the account alone.
            case EngineEventKind.Account or EngineEventKind.Courses or EngineEventKind.News or EngineEventKind.PendingChoices or EngineEventKind.RunEnded or EngineEventKind.Settings or EngineEventKind.Recordings:
                var last = _source;
                ReadAll();
                FollowFiles(last, kind);
                AskForLessons();
                break;
            default: return;
        }
        Refresh();
        AskIfWanted();
    }

    /// <summary>What «Parti da qui» does.</summary>
    public void Start(HomeGo go)
    {
        if (go.Kind == HomeGoKind.Files) OpenNews();
        else if (go.LessonId is { } lesson) Play(lesson, go.CourseId);
    }

    public void Play(HomeCard card)
    {
        if (card.Next is { } next) Play(next.LessonId, card.Id);
    }

    public void Play(HomeLessonRow lesson) => Play(lesson.Id, lesson.CourseId);

    public void Play(string lesson, long course)
    {
        if (_source.Home?.Cards.FirstOrDefault(card => card.CourseId == course) is { } card && PanelModelBuilder.NeedsSignIn(card, _source.Tray)) engine()?.SignInToRecordings();
        else go(ShellPage.Lesson(lesson, course));
    }

    /// <summary>«In aula»: the latest lesson of the course was seen there.</summary>
    public void Mark(HomeCard card, PointerSpot? at)
    {
        if (card.MarkTarget is { } id && _source.Home?.Cards.FirstOrDefault(item => item.CourseId == card.Id)?.Lessons.FirstOrDefault(lesson => lesson.Id == id) is { } lesson && clicks?.Counts(id, at) != false) Mark(id, builder.Marked(lesson));
    }

    public void Tick(HomeLessonRow lesson, PointerSpot? at)
    {
        if (lesson.CanCheck && clicks?.Counts(lesson.Id, at) != false) Mark(lesson.Id, builder.Marked(lesson));
    }

    /// <summary>The box of a lesson that stays where it is when it is done.</summary>
    public void Toggle(HomeLesson lesson)
    {
        if (!lesson.CheckboxEnabled) return;
        if (!lesson.IsDone) { Mark(lesson.Id, builder.Marked(lesson)); return; }
        Click(lesson.Id, TickKind.NotDone, live => live.SetLessonDone(lesson.Id, false, leavesWatchlist: false));
    }

    private void Mark(string lesson, HomeToast done)
    {
        if (Click(lesson, TickKind.Done, live => live.SetLessonDone(lesson, true, leavesWatchlist: false)) == TickClick.Sent) _clicked = (lesson, done);
    }

    /// <summary>Asks for a tick or its «Annulla». What the message says of it comes with its outcome, in TICKS (#918 A14-F03).</summary>
    private TickClick Click(string lesson, TickKind kind, Func<Engine, int> command)
    {
        var click = _ticks.Click(lesson, kind, Read<TicksModel>(), () => engine() is { } live && command(live) == Status.Ok);
        if (click == TickClick.Ignored) FollowTick();
        else
        {
            // A new click has the say: what was on screen was about something else.
            (_toast, _fileDone, _isTickToast) = (TickToast(), null, true);
            DrawToast();
        }
        return click;
    }

    /// <summary>The message as the ticks have it now.</summary>
    private HomeToast? TickToast() => _ticks.Error switch
    {
        TickError.NotUndone => builder.NotUndone with { CanUndo = _ticks.Offer is not null },
        { } => builder.Refused,
        null => _ticks.Offer is { } offer && _clicked is { } clicked && clicked.Lesson == offer.LessonId ? clicked.Done : null,
    };

    /// <summary>The ticks changed by themselves: a message about them follows.</summary>
    private void FollowTick()
    {
        if (!_isTickToast) return;
        _toast = TickToast();
        DrawToast();
    }

    private void ForgetTicks()
    {
        _ticks.Forget();
        (_clicked, _isTickToast) = (null, false);
    }

    /// <summary>The Watchlist button of the Mac's row, here an item of its menu (#933).</summary>
    public void Watch(HomeLessonRow lesson)
    {
        if (engine() is not { } running || running.SetLessonWatchlisted(lesson.Id, lesson.CourseId, !lesson.InWatchlist) == Status.Ok) return;
        Say(builder.WatchlistRefused);
    }

    /// <summary>The button of the message, or Ctrl+Z: what was done last.</summary>
    public void Undo()
    {
        if (_fileDone is not null)
        {
            UndoFile();
            return;
        }
        if (_isTickToast && _ticks.Offer is { } offer)
        {
            Click(offer.LessonId, TickKind.Undo, live => live.UndoLessonDone(offer.LessonId));
            return;
        }
        HideToast();
    }

    public void HideToast()
    {
        _ticks.Dismiss();
        Say(null);
    }

    /// <summary>One message at a time, about what was done last: Undo is about that too.</summary>
    private void Say(HomeToast? toast)
    {
        (_toast, _fileDone, _isTickToast) = (toast, null, false);
        DrawToast();
    }

    public void OpenCourse(long id) => go(ShellPage.Course(id));
    public void OpenNews() => go(new(ShellPageKind.News));
    public void OpenWatchlist() => go(new(ShellPageKind.Watchlist));

    public void Act(HomeNotice notice)
    {
        if (notice.Action is not null) perform(notice.Command);
    }

    public void OpenFile(HomeFileRow file) => Show(file, CourseFiles.Opens(file.Path));
    public void Reveal(HomeFileRow file) => Show(file, false);

    private void Show(HomeFileRow file, bool open)
    {
        if (PathOf(file) is { } path) show(path, open);
    }

    /// <summary>The full path of a file, null for one that is not in the folder of its course.</summary>
    public string? PathOf(HomeFileRow file) => PathOf(file.CourseId, file.Path);

    private string? PathOf(long course, string path) =>
        CourseFiles.Find(_source.Settings?.RootPath, _source.Courses?.Courses.FirstOrDefault(item => item.Id == course)?.Folder, path);

    /// <summary>Without this a course says «loading» until the next sync (#925). The engine skips the fresh lists and opens no window.</summary>
    private void AskForLessons()
    {
        if (_source.Settings?.Recordings.Access != SettingsRecordingsAccess.Ready) { _lessons.Forget(); return; }
        if (_draw is null || !_isVisible) return;
        var loading = (_source.Home?.Cards ?? []).Where(card => card.LessonsState == HomeCardsItemLessonsState.Loading).Select(card => card.CourseId);
        _lessons.Ask(_source.Account?.UserId, loading, () => engine()?.RefreshRecordings(0, force: false) == Status.Ok);
    }

    private void ReadAll()
    {
        // TICKS first: what is read after it is never older than the outcomes it brings.
        var ticks = Read<TicksModel>();
        _source = new(Read<HomeModel>(), Read<TrayModel>(), Read<CoursesModel>(), Read<SettingsModel>(), Read<AccountModel>());
        _since = ticks?.Since ?? _since;
        var before = (_ticks.Offer, _ticks.Error);
        _ticks.Read(ticks, id => _source.Home?.Cards.SelectMany(card => card.Lessons).FirstOrDefault(lesson => lesson.Id == id)?.IsDone);
        if (before == (_ticks.Offer, _ticks.Error)) return;
        // The outcome of what was clicked last: it has the say over an older message.
        if (_ticks.Offer is not null || _ticks.Error is not null) (_fileDone, _isTickToast) = (null, true);
        FollowTick(); // at once: the page may take a while to be made
    }

    /// <summary>One page at a time: what changes meanwhile asks for one more, and the old one is not drawn.</summary>
    private async void Refresh()
    {
        _isStale = true;
        if (_isMaking) return;
        _isMaking = true;
        try
        {
            while (_isStale && _draw is not null)
            {
                _isStale = false;
                var (source, layout, since) = (_source, Layout, _since);
                var page = await (make ?? Task.Run)(() => builder.Build(source, layout));
                if (_isStale || _draw is null) continue;
                Draw(page);
                _ticks.Drawn(since); // a click is answered only against the page that is on screen
            }
        }
        finally { _isMaking = false; }
    }

    private void DrawToast()
    {
        if (_shown is { } page) Draw(page);
    }

    private void Draw(HomePage page)
    {
        page = page with { Toast = _toast, Renaming = _renaming is { } file ? (file.CourseId, file.Id) : null };
        if (_draw is null || page == _shown) return;
        _shown = page;
        _draw(page);
    }

    private T? Read<T>(long argument = 0) where T : class, IReadModel
    {
        try { return engine()?.Read<T>(argument, out var model) == Status.Ok ? model : null; }
        catch (JsonException error) { Debug.WriteLine(error); return null; }
    }
}
