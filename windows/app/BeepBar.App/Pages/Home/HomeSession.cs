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
internal sealed class HomeSession(Func<Engine?> engine, HomeBuilder builder, Action<ShellPage> go, Action<string, bool> show, Action<PanelCommand> perform, LessonClicks? clicks = null, Func<Func<HomePage>, Task<HomePage>>? make = null, TimeProvider? clock = null)
{
    private static readonly HomePage.Source Nothing = new(null, null, null, null, null);

    private HomePage.Source _source = Nothing;
    private Action<HomePage>? _draw;
    private HomePage? _shown;
    private long? _drawnOwner;
    private HomeToast? _toast;
    /// <summary>The lesson that was marked last, which can be taken back.</summary>
    private string? _marked;
    // Only the latest click can own the toast. Status.Ok accepts a tick before history is written (#918).
    private readonly TimeProvider _clock = clock ?? TimeProvider.System;
    private (string Id, HomeToast Done, long Started)? _pending;
    /// <summary>A page is being made, and since then something changed.</summary>
    private bool _isMaking, _isStale;
    private bool _isVisible = true;
    /// <summary>What the engine knows.</summary>
    private bool _told;
    private readonly LessonLists _lessons = new();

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
        Tell(_isVisible);
        ReadAll();
        AskForLessons();
        _isStale = true;
        DrawPage(builder.Build(_source, Layout)); // here: there is nothing else to show meanwhile
    }

    /// <summary>False while the window is minimised: the engine then reads no files for the page.</summary>
    public void Visible(bool visible)
    {
        _isVisible = visible;
        Tell(visible && _draw is not null);
        AskForLessons(); // what came up while nobody was looking
    }

    private void Tell(bool shown)
    {
        if (shown != _told && engine()?.ShowHome(shown) is not null) _told = shown;
    }

    public void Close()
    {
        Tell(false);
        _drawnOwner = null;
        _pending = null;
        (_draw, _source, _shown, _toast, _marked) = (null, Nothing, null, null, null);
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
        if (active) Refresh();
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
                _source = _source with { Tray = tray };
                break;
            // Signing out forgets the courses and publishes the account alone.
            case EngineEventKind.Account or EngineEventKind.Courses or EngineEventKind.News or EngineEventKind.PendingChoices or EngineEventKind.RunEnded or EngineEventKind.Settings or EngineEventKind.Recordings: ReadAll(); AskForLessons(); break;
            default: return;
        }
        Refresh();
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
        if (LessonEngine() is not { } running) return;
        _pending = null;
        bool taken = running.SetLessonDone(lesson.Id, false, leavesWatchlist: false) == Status.Ok;
        (_marked, _toast) = (null, taken ? null : builder.Refused);
        DrawToast();
    }

    private void Mark(string lesson, HomeToast done)
    {
        if (LessonEngine() is not { } running) return;
        bool taken = running.SetLessonDone(lesson, true, leavesWatchlist: false) == Status.Ok;
        _pending = taken ? (lesson, done, _clock.GetTimestamp()) : null;
        (_marked, _toast) = (null, taken ? null : builder.Refused);
        DrawToast();
    }

    /// <summary>The Watchlist button of the Mac's row, here an item of its menu (#933).</summary>
    public void Watch(HomeLessonRow lesson)
    {
        if (LessonEngine() is not { } running || running.SetLessonWatchlisted(lesson.Id, lesson.CourseId, !lesson.InWatchlist) == Status.Ok) return;
        _pending = null;
        (_marked, _toast) = (null, builder.WatchlistRefused);
        DrawToast();
    }

    public void Undo()
    {
        if (_marked is not { } lesson || LessonEngine() is not { } running) { HideToast(); return; }
        if (running.UndoLessonDone(lesson) != Status.Ok)
        {
            _toast = builder.NotUndone;
            DrawToast();
            return;
        }
        HideToast();
    }

    public void HideToast()
    {
        (_marked, _toast) = (null, null);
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
    public string? PathOf(HomeFileRow file) =>
        CourseFiles.Find(_source.Settings?.RootPath, _source.Courses?.Courses.FirstOrDefault(course => course.Id == file.CourseId)?.Folder, file.Path);

    /// <summary>Without this a course says «loading» until the next sync (#925). The engine skips the fresh lists and opens no window.</summary>
    private void AskForLessons()
    {
        if (_source.Settings?.Recordings.Access != SettingsRecordingsAccess.Ready) { _lessons.Forget(); return; }
        if (_draw is null || !_isVisible) return;
        var loading = (_source.Home?.Cards ?? []).Where(card => card.LessonsState == HomeCardsItemLessonsState.Loading).Select(card => card.CourseId);
        _lessons.Ask(_source.Account?.UserId, loading, () => engine()?.RefreshRecordings(0, force: false) == Status.Ok);
    }

    // A WeBeep sign-in may expire while the engine still knows whose lessons these are.
    // The engine decides whether that owner's recording data can be changed (#918).
    private static long? LessonOwner(AccountModel? account) =>
        account is { State: not AccountState.NotConnected } ? account.UserId : null;

    private void ReadAll()
    {
        var owner = LessonOwner(_source.Account);
        _source = new(Read<HomeModel>(), Read<TrayModel>(), Read<CoursesModel>(), Read<SettingsModel>(), Read<AccountModel>());
        // An event can land between the five reads. Retry just the owner and lessons once,
        // back to back. If they still disagree, wait for a fresh page before acting (#918).
        if (_source is { Home: { } first, Account: { } last } && first.Generation != last.Generation)
            _source = _source with { Home = Read<HomeModel>(), Account = Read<AccountModel>() };
        if (LessonOwner(_source.Account) is not { } current || current != owner)
        {
            _drawnOwner = null;
            (_pending, _marked, _toast) = (null, null, null);
            return;
        }
        // Reads can straddle an account switch. Only pair a completion with the account from
        // the same engine snapshot. An unrelated publication is no evidence of failure (#918).
        if (_pending is not { } mark) return;
        // HOME carries state, not a command receipt. Ignore late completions beyond one toast
        // lifetime so a later playback cannot resurrect a failed click. No timer while idle.
        if (_clock.GetElapsedTime(mark.Started) >= TimeSpan.FromSeconds(6)) _pending = null;
        else if (_source.Home is { } home && _source.Account?.Generation == home.Generation && home.CompletedLessonIds.Contains(mark.Id))
        {
            (_pending, _marked, _toast) = (null, mark.Id, mark.Done);
        }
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
                var (source, layout) = (_source, Layout);
                var page = await (make ?? Task.Run)(() => builder.Build(source, layout));
                if (!_isStale && _draw is not null) DrawPage(page);
            }
        }
        finally { _isMaking = false; }
    }

    private void DrawPage(HomePage page)
    {
        // A toast redraw still uses the old controls. Only a newly built page can accept the
        // new owner's clicks, even when both students have exactly the same lessons (#918).
        _drawnOwner = _source.Account?.Generation == _source.Home?.Generation ? LessonOwner(_source.Account) : null;
        Draw(page);
    }

    private Engine? LessonEngine()
    {
        // The account publication may still be queued. Check the engine receiving the command
        // rather than trusting the last event or the lesson ID, which another student can share.
        if (_drawnOwner is not { } owner || engine() is not { } running) return null;
        try
        {
            return running.Read<AccountModel>(0, out var account) == Status.Ok
                && LessonOwner(account) == owner ? running : null;
        }
        catch (JsonException error) { Debug.WriteLine(error); return null; }
    }

    private void DrawToast()
    {
        if (_shown is { } page) Draw(page);
    }

    private void Draw(HomePage page)
    {
        page = page with { Toast = _toast };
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
