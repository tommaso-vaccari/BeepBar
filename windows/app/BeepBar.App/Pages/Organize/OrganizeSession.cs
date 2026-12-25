using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>
/// The sheet «Organizza le cartelle» without its controls: one for the window, over whichever page is open. The engine keeps
/// the sheet and moves the files; this reads it and passes the clicks on. UI thread only.
/// </summary>
/// <param name="engine">Null until the engine runs, and with a Core that has none.</param>
/// <param name="show">Shows a folder, given by its full path, in Explorer.</param>
internal sealed class OrganizeSession(Func<Engine?> engine, OrganizeBuilder builder, Action<string, bool> show)
{
    private CoursesCourseCard? _course;
    private long _id;
    private LayoutChoice? _chosen;
    /// <summary>The engine has a sheet of ours, on the screen or not.</summary>
    private bool _active;
    /// <summary>The user closed it. Only a move that fails brings it back.</summary>
    private bool _hidden;
    private bool _wasMoving;

    /// <summary>What is on the screen now, null without a sheet.</summary>
    public OrganizePage? Shown { get; private set; }

    /// <summary>Gets the sheet whenever it changes, null when it goes.</summary>
    public event Action<OrganizePage?>? Changed;

    /// <summary>A new window, or an engine that has just started: files may still move from before.</summary>
    public void Start()
    {
        if (_active || Read<OrganizeModel>()?.Sheet is not { } sheet) return;
        // A preview with a problem is a move that failed while no window could say so: one that the user closed is closed in the engine too.
        (_id, _active, _hidden, _wasMoving) = (sheet.CourseId, true, true, sheet is { Step: OrganizeSheetStep.Preview, Problem: not null });
        Refresh();
        // Any other step waits for an answer that nobody can give any more.
        if (_active && _hidden && !_wasMoving) End();
    }

    /// <param name="restore">Starts from the preview of going back to WeBeep's layout.</param>
    public void Open(long course, bool restore)
    {
        if (engine() is not { } running) return;
        int status = running.OrganizeOpen(course, restore);
        // One at a time: the files that are moving are what there is to see.
        if (status == Status.Busy && Read<OrganizeModel>()?.Sheet is { } busy) (course, status) = (busy.CourseId, Status.Ok);
        (_id, _course, _chosen, _hidden, _wasMoving, _active) = (course, Card(course), null, false, false, status == Status.Ok);
        if (_active) Refresh();
        else Draw(builder.Refused(_course?.ShortName ?? "", status, Read<CoursesModel>()?.RecoveryBlocked == true));
    }

    /// <summary>The engine published something of this <see cref="EngineEventKind"/>.</summary>
    public void Published(int kind)
    {
        if (_active && kind == EngineEventKind.Courses) Refresh();
    }

    public void Choose(LayoutChoice layout)
    {
        if (Shown?.Step != OrganizeSheetStep.Choose || !_active) return;
        _chosen = layout;
        Refresh();
    }

    public void Continue()
    {
        if (Shown is { CanContinue: true } page) engine()?.OrganizePreview(page.Target, page.MovesEditedFiles);
    }

    /// <summary>The notes in a file count as an edit. The plan is made again.</summary>
    public void MoveEditedFiles(bool move)
    {
        if (Shown is { Step: OrganizeSheetStep.Preview } page && page.MovesEditedFiles != move) engine()?.OrganizePreview(page.Target, move);
    }

    public void Back()
    {
        if (Shown?.Step != OrganizeSheetStep.Preview) return;
        _chosen = Shown.Target;
        engine()?.OrganizeBack();
    }

    /// <summary>The only place where files move: with the plan that is on the screen.</summary>
    public void Apply()
    {
        if (Shown is { CanApply: true, PlanId: { } plan }) engine()?.OrganizeApply(plan);
    }

    /// <summary>The preview of going back to the layout of before. Nothing moves until it is confirmed too.</summary>
    public void Undo()
    {
        if (Shown is { Step: OrganizeSheetStep.Done, Previous: { } previous } page) engine()?.OrganizePreview(previous, page.MovesEditedFiles);
    }

    public void ShowFolder()
    {
        string? path = CourseFiles.Find(Read<SettingsModel>()?.RootPath, _course?.Folder, "");
        Dismiss();
        if (path is not null) show(Path.TrimEndingDirectorySeparator(path), false);
    }

    /// <summary>The sheet leaves the screen. Files that are moving go on.</summary>
    public void Dismiss()
    {
        if (Shown is not { } page) return;
        _hidden = true;
        if (_active && page.Step != OrganizeSheetStep.Moving) engine()?.OrganizeClose();
        Draw(null);
    }

    private void Refresh()
    {
        if (Read<OrganizeModel>() is not { } model) return;
        if (model.Sheet is not { } sheet)
        {
            // Right after the command the engine may not have published the sheet yet.
            if (Shown is null && !_hidden) return;
            _active = false;
            Draw(null);
            return;
        }
        if (sheet.CourseId != _id) return;
        if (_hidden)
        {
            if (sheet.Step == OrganizeSheetStep.Moving) { _wasMoving = true; return; }
            if (!_wasMoving) return;
            if (sheet.Step == OrganizeSheetStep.Done) { End(); return; }
            _hidden = false;
        }
        _wasMoving = sheet.Step == OrganizeSheetStep.Moving;
        _course ??= Card(_id);
        Draw(builder.Build(sheet, _course?.ShortName ?? "", _chosen));
    }

    private void End()
    {
        _active = false;
        engine()?.OrganizeClose();
    }

    private void Draw(OrganizePage? page)
    {
        if (page == Shown) return;
        Shown = page;
        Changed?.Invoke(page);
    }

    private CoursesCourseCard? Card(long id) => Read<CoursesModel>()?.Courses.FirstOrDefault(card => card.Id == id);

    private T? Read<T>() where T : class, IReadModel
    {
        try { return engine()?.Read<T>(0, out var model) == Status.Ok ? model : null; }
        catch (JsonException error) { Debug.WriteLine(error); return null; }
    }
}
