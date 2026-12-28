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
    private long? _expanded;
    private PanelAction? _undo;
    private bool _open;

    /// <summary>The panel has something new to draw.</summary>
    public event Action<PanelContent>? Changed;

    /// <summary>The panel is about to show: nothing was read while it was closed.</summary>
    public void Open()
    {
        _open = true;
        _look ??= load();
        _courses.Clear();
        _settings = Read<SettingsModel>();
        Refresh();
    }

    /// <summary>As on the Mac, «Annulla» goes with the panel.</summary>
    public void Close()
    {
        (_open, _undo, _expanded, _settings) = (false, null, null, null);
        _courses.Clear();
    }

    /// <summary>The engine published something of this <see cref="EngineEventKind"/>.</summary>
    public void Published(int kind)
    {
        if (!_open) return;
        // The progress of a sync arrives ten times a second and changes neither.
        if (kind != EngineEventKind.SyncStatus) _courses.Clear();
        if (kind == EngineEventKind.Settings) _settings = Read<SettingsModel>();
        Refresh();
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

    private void Refresh()
    {
        var source = new PanelModel.Source(Read<TrayModel>(), Read<HomeModel>(), Read<SyncStatusModel>(), _settings, Course, folder?.Invoke());
        var model = builder.Build(source, _undo);
        // A course that has nothing left to do here opens its page instead.
        if (_expanded is { } id && !model.Courses.Any(course => course.Id == id && !course.OpensPage)) _expanded = null;
        Changed?.Invoke(new PanelContent(model, _expanded is { } open ? builder.Detail(source, open, _undo) : null, _expanded, _look!));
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
