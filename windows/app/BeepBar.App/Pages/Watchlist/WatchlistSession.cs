using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>The page «Watchlist» without its controls: reads the engine while the page is open and passes the clicks on. UI thread only.</summary>
/// <param name="engine">Null until the engine runs, and with a Core that has none.</param>
internal sealed class WatchlistSession(Func<Engine?> engine, WatchlistBuilder builder, Action<ShellPage> go, LessonLinks? links = null, LessonClicks? clicks = null)
{
    private const string Refused = "the_watchlist_can_t_be_changed_right_now_sign_in_d0806b";
    private static readonly WatchlistPage.Source Nothing = new(null, null);

    /// <summary>The groups stay closed until BeepBar quits, as on the Mac.</summary>
    private readonly HashSet<WatchlistWatchlistLessonGroup> _folded = [];
    /// <summary>As on the Mac, the order within a course; the newest lesson is the first until the user says otherwise.</summary>
    public bool OldestFirst { get; private set; }
    private WatchlistPage.Source _source = Nothing;
    /// <summary>TICKS.since as read with <see cref="_source"/>.</summary>
    private long _since;
    private Action<WatchlistPage>? _draw;
    public WatchlistPage? Shown { get; private set; }
    private string? _problem;
    private readonly TickWatch _ticks = new();
    /// <summary>The row that was clicked last: its lesson may be off the list by the time it is saved.</summary>
    private WatchlistRow? _clicked;
    private readonly LessonLists _lessons = new();

    /// <summary>Asks before a lesson that is only here is deleted. The answer is <see cref="Delete"/>.</summary>
    public Action<WatchlistRow> AskDelete { get; set; } = _ => { };

    /// <summary>Also while the page is closed: a lesson is added from anywhere.</summary>
    public bool CanAdd => Read<WatchlistModel>()?.CanAddLessons == true;

    /// <summary>The courses that a lesson can be added to.</summary>
    public IReadOnlyList<(long Id, string Name)> Courses => [.. (Read<CoursesModel>()?.Courses ?? []).Where(course => course.IsEnabled).Select(course => (course.Id, course.ShortName))];

    /// <param name="draw">Gets the page now and whenever it changes, until <see cref="Close"/>.</param>
    public void Open(Action<WatchlistPage> draw)
    {
        _draw = draw;
        _lessons.Forget();
        ForgetTicks(); // also when the engine started again
        ReadAll();
        AskForLessons();
        Refresh();
    }

    public void Close()
    {
        links?.Quiet();
        (_draw, Shown, _source, _problem) = (null, null, Nothing, null);
        ForgetTicks();
        _lessons.Forget();
    }

    /// <summary>The engine started after the page opened.</summary>
    public void EngineStarted()
    {
        if (_draw is { } draw) Open(draw);
    }

    /// <summary>False while another window has the keyboard, which a redraw must not take.</summary>
    public bool IsActive { get; private set; } = true;

    public void Activated(bool active) => IsActive = active;

    /// <summary>The engine published something of this <see cref="EngineEventKind"/>.</summary>
    public void Published(int kind)
    {
        if (_draw is null || kind is not (EngineEventKind.Recordings or EngineEventKind.Courses or EngineEventKind.Account or EngineEventKind.Settings)) return;
        ReadAll();
        AskForLessons();
        Refresh();
    }

    private void ReadAll()
    {
        // TICKS first: what is read after it is never older than the outcomes it brings.
        var ticks = Read<TicksModel>();
        _source = new(Read<WatchlistModel>(), Read<CoursesModel>());
        _since = ticks?.Since ?? _since;
        var error = _ticks.Error;
        _ticks.Read(ticks, id => _source.Watchlist?.Lessons.FirstOrDefault(entry => entry.Lesson.Id == id)?.Lesson.IsDone);
        if (_ticks.Error is not null && _ticks.Error != error) _problem = null; // the outcome of what was clicked last
    }

    /// <summary>
    /// As the Mac's Watchlist (#933): the synced courses, and the courses of the saved lessons, also the ones that are not
    /// synced, which a request for «0» leaves out. A lesson added from a link needs no list.
    /// </summary>
    private void AskForLessons()
    {
        if (_source.Watchlist is not { Access: WatchlistAccess.Ready } watchlist) { _lessons.Forget(); return; }
        var synced = (_source.Courses?.Courses ?? []).Where(course => course.IsEnabled).Select(course => course.Id).ToHashSet();
        var saved = watchlist.Lessons.Where(entry => entry.Group != WatchlistWatchlistLessonGroup.Added).Select(entry => entry.CourseId).OfType<long>().ToHashSet();
        _lessons.Ask(Read<AccountModel>()?.UserId, synced.Union(saved), () =>
        {
            // «0» alone says whether the engine takes requests now. The answer to one course does not: making everything
            // again for it, at each event that the accepted requests publish, would never end (#933).
            if (engine() is not { } live || live.RefreshRecordings(0, force: false) != Status.Ok) return false;
            foreach (long course in saved.Except(synced)) live.RefreshRecordings(course, force: false);
            return true;
        });
    }

    public void Fold(WatchlistRow group)
    {
        if (!_folded.Remove(group.Group)) _folded.Add(group.Group);
        Refresh();
    }

    public void Sort(bool oldestFirst)
    {
        OldestFirst = oldestFirst;
        Refresh();
    }

    public void Play(WatchlistRow row)
    {
        if (row is { Id: { } id, CanPlay: true }) go(ShellPage.Lesson(id, row.CourseId));
    }

    /// <summary>Its page on Webex, in the browser or on the clipboard.</summary>
    public void Link(WatchlistRow row, bool copies)
    {
        if (row is not { Id: { } id, CanPlay: true }) return;
        Say(null);
        links?.Ask(id, copies, Say);

        void Say(string? problem)
        {
            _problem = problem;
            Refresh();
        }
    }

    /// <summary>A tick here also takes the lesson off the list, once it is saved (spec 02).</summary>
    /// <param name="at">Where the pointer pressed; null from the keys or the menu.</param>
    public void Tick(WatchlistRow row, PointerSpot? at)
    {
        if (row is not { Id: { } id, CanCheck: true } || clicks?.Counts(id, at) == false) return;
        bool done = !row.IsDone;
        if (Click(id, done ? TickKind.Done : TickKind.NotDone, live => live.SetLessonDone(id, done, done && row.CanLeave)) == TickClick.Sent) _clicked = row;
        Refresh();
    }

    /// <summary>The lesson that was ticked last is as before the tick, and back on the list if that took it off: the engine's undo does both (#933).</summary>
    public void Undo()
    {
        if (_ticks.Offer is not { } offer) return;
        Click(offer.LessonId, TickKind.Undo, live => live.UndoLessonDone(offer.LessonId));
        Refresh();
    }

    public void ForgetToast()
    {
        _ticks.Dismiss();
        Refresh();
    }

    /// <summary>Asks for a tick or its «Annulla». What the page says of it comes with its outcome, in TICKS (#918 A14-F01).</summary>
    private TickClick Click(string lesson, TickKind kind, Func<Engine, int> command)
    {
        var click = _ticks.Click(lesson, kind, Read<TicksModel>(), () => engine() is { } live && command(live) == Status.Ok);
        if (click != TickClick.Ignored) _problem = null;
        return click;
    }

    private void ForgetTicks()
    {
        _ticks.Forget();
        _clicked = null;
    }

    /// <summary>What did not happen to the lesson that was clicked. A refused undo uses the Mac's words.</summary>
    private string? TickProblem => _ticks.Error switch
    {
        TickError.Refused => builder[Refused],
        TickError.NotSaved => builder["couldn_t_save_the_lesson_status_try_again_f8727e"],
        TickError.NotUndone => builder["couldn_t_undo_the_lesson_stays_marked_as_done_e4d7b8"],
        _ => null,
    };

    public void Remove(WatchlistRow row)
    {
        if (row.Id is not { } id) return;
        if (!row.CanLeave) { AskDelete(row); return; }
        Ask(live => live.SetLessonWatchlisted(id, row.CourseId, false));
        Refresh();
    }

    public void Delete(WatchlistRow row)
    {
        if (row.Id is { } id) Ask(live => live.DeleteLesson(id));
        Refresh();
    }

    /// <summary>Null once the lesson is added, otherwise what to say under the field.</summary>
    public string? Add(string link, string title, long? course) => (engine()?.AddLesson(link.Trim(), title.Trim(), course ?? 0) ?? Status.State) switch
    {
        Status.Ok => null,
        Status.InvalidArgument => builder["paste_the_link_of_a_politecnico_webex_recording_bda0a7"],
        Status.Busy => builder["this_lesson_is_already_in_your_watchlist_0dac74"],
        _ => builder[Refused],
    };

    public void SignIn()
    {
        Ask(live => live.SignInToRecordings());
        Refresh();
    }

    private bool Ask(Func<Engine, int> command)
    {
        bool taken = engine() is { } live && command(live) == Status.Ok;
        _problem = taken ? null : builder[Refused];
        _ticks.ClearError();
        return taken;
    }

    private void Refresh()
    {
        if (_draw is null) return;
        var done = _ticks.Offer is { } offer && _clicked is { } row && row.Id == offer.LessonId ? builder.Done(row) : null;
        _draw(Shown = builder.Build(_source, _folded, OldestFirst, _problem ?? TickProblem, done));
        _ticks.Drawn(_since); // a click is answered only against the page that is on screen
    }

    private T? Read<T>() where T : class, IReadModel
    {
        try { return engine()?.Read<T>(0, out var model) == Status.Ok ? model : null; }
        catch (JsonException error) { Debug.WriteLine(error); return null; }
    }
}
