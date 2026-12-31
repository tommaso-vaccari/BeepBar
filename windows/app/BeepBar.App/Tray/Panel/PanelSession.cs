using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>Everything the panel draws: the engine's state and what the user did with the panel.</summary>
internal sealed record PanelContent(PanelModel Model, PanelDetail? Detail, long? Expanded, PanelPreferences Look);

/// <summary>
/// The panel without its window: reads the engine while it is open, keeps the open course and the last mark that can be
/// undone, and passes the clicks on. UI thread only.
/// </summary>
/// <param name="engine">Null until the engine runs, and with a Core that has none.</param>
/// <param name="load">Reads the preferences, when the panel first opens.</param>
/// <param name="perform">Does what a click asks for; false when it could not and opened BeepBar instead.</param>
/// <param name="hide">Closes the panel.</param>
/// <param name="folder">What the courses folder needs from the user.</param>
internal sealed class PanelSession(Func<Engine?> engine, PanelModelBuilder builder, Func<PanelPreferences> load, Action<PanelPreferences> save,
    Func<PanelAction, bool> perform, Action hide, Func<FolderNotice?>? folder = null)
{
    private readonly Dictionary<long, CourseModel?> _courses = [];
    private PanelPreferences? _look;
    private SettingsModel? _settings;
    private TrayModel? _tray;
    private HomeModel? _home;
    private long? _expanded;
    private PanelAction? _undo;
    private bool _open;
    private readonly LessonLists _lessons = new();

    /// <summary>The panel has something new to draw.</summary>
    public event Action<PanelContent>? Changed;

    /// <summary>The panel is about to show: nothing was read while it was closed.</summary>
    public void Open()
    {
        _open = true;
        _look ??= load();
        _courses.Clear();
        _settings = Read<SettingsModel>();
        _lessons.Forget();
        AskForLessons(Refresh());
    }

    /// <summary>As on the Mac, «Annulla» goes with the panel.</summary>
    public void Close()
    {
        (_open, _undo, _expanded, _settings, _tray, _home) = (false, null, null, null, null, null);
        _lessons.Forget();
        _courses.Clear();
    }

    /// <summary>The engine published something of this <see cref="EngineEventKind"/>.</summary>
    public void Published(int kind)
    {
        if (!_open) return;
        // The progress of a sync arrives ten times a second and changes neither.
        if (kind != EngineEventKind.SyncStatus) _courses.Clear();
        // The access to the lessons is in the settings and changes with the recordings too.
        if (kind is EngineEventKind.Settings or EngineEventKind.Recordings) _settings = Read<SettingsModel>();
        var home = Refresh(isProgress: kind == EngineEventKind.SyncStatus);
        if (kind != EngineEventKind.SyncStatus) AskForLessons(home);
    }

    /// <summary>How the panel draws the courses, for the settings too.</summary>
    public PanelPreferences Preferences => _look ??= load();

    public void SetGrid(bool grid) => SetPreferences(Preferences with { Grid = grid });

    public void SetPreferences(PanelPreferences look)
    {
        if (Preferences == look) return;
        save(_look = look);
        if (_open) Refresh();
    }

    /// <summary>A click on a course: its actions open in place, one course at a time.</summary>
    public void Toggle(PanelCourse course)
    {
        if (course.OpensPage) { Perform(new(PanelCommand.OpenCourse, course.Id)); return; }
        _expanded = _expanded == course.Id ? null : course.Id;
        Refresh();
    }

    public void Perform(PanelAction action)
    {
        switch (action.Command)
        {
            // These show their effect in place, so the panel stays.
            case PanelCommand.Sync or PanelCommand.Stop:
                perform(action);
                break;
            case PanelCommand.MarkDone or PanelCommand.Undo:
                if (!perform(action))
                {
                    // A refused «Annulla» opens nothing: the panel and its offer stay, as on the Mac.
                    if (action.Command == PanelCommand.MarkDone) hide();
                    return;
                }
                _undo = action.Command == PanelCommand.MarkDone ? new(PanelCommand.Undo, action.CourseId, action.LessonId) : null;
                _courses.Clear();
                Refresh();
                break;
            default:
                hide();
                perform(action);
                break;
        }
    }

    /// <summary>
    /// The next lesson of a course can be played from here only once its list is there (#933). Unlike a page, the panel
    /// asks only while a course has no list and none has failed: it opens many times a day, and asking the engine for
    /// lists it has would fetch them again every five minutes.
    /// </summary>
    private void AskForLessons(HomeModel? home)
    {
        if (_settings?.Recordings.Access != SettingsRecordingsAccess.Ready) { _lessons.Forget(); return; }
        var loading = (home?.Cards ?? []).Where(card => card.LessonsState == HomeCardsItemLessonsState.Loading).Select(card => card.CourseId).ToArray();
        if (loading.Length == 0) return;
        _lessons.Ask(Read<AccountModel>()?.UserId, loading, () => engine()?.RefreshRecordings(0, force: false) == Status.Ok);
    }

    /// <param name="isProgress">
    /// The progress of a sync, ten times a second: HOME is read again only when the sync starts or ends (#918 A14-F05).
    /// The same rule as <see cref="HomeSession.Published"/>.
    /// </param>
    private HomeModel? Refresh(bool isProgress = false)
    {
        var tray = Read<TrayModel>();
        if (!isProgress || _home is null || tray?.ShellState != _tray?.ShellState || tray?.LastSyncAt != _tray?.LastSyncAt) _home = Read<HomeModel>();
        _tray = tray;
        var source = new PanelModel.Source(tray, _home, Read<SyncStatusModel>(), _settings, Course, folder?.Invoke());
        var model = builder.Build(source, _undo);
        // A course that has nothing left to do here opens its page instead.
        if (_expanded is { } id && !model.Courses.Any(course => course.Id == id && !course.OpensPage)) _expanded = null;
        Changed?.Invoke(new PanelContent(model, _expanded is { } open ? builder.Detail(source, open, _undo) : null, _expanded, _look!));
        return source.Home;
    }

    /// <summary>COURSE has every lesson and file of a course: read once, and only for a course the panel shows more of.</summary>
    private CourseModel? Course(long id)
    {
        if (!_courses.TryGetValue(id, out var course)) _courses[id] = course = Read<CourseModel>(id);
        return course;
    }

    private T? Read<T>(long argument = 0) where T : class, IReadModel
    {
        try { return engine()?.Read<T>(argument, out var model) == Status.Ok ? model : null; }
        catch (JsonException error) { Debug.WriteLine(error); return null; }
    }
}
