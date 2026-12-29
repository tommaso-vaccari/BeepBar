using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>The sheet «Cartelle dei moduli» without its controls: reads the engine's while it is open and passes the clicks on. UI thread only.</summary>
/// <param name="engine">Null until the engine runs, and with a Core that has none.</param>
internal sealed class ModuleFoldersSession(Func<Engine?> engine, OrganizeBuilder builder)
{
    private long _id;
    private string _course = "";
    private bool _active;
    private long? _editing;
    /// <summary>The engine keeps a plan until the next one: this one is not to be shown again.</summary>
    private string? _discarded;

    public ModuleFoldersPage? Shown { get; private set; }

    /// <summary>The folder being written for the module of <see cref="ModuleFoldersPage.Editing"/>.</summary>
    public string Draft { get; set; } = "";

    /// <summary>Gets the sheet whenever it changes, null when it goes.</summary>
    public event Action<ModuleFoldersPage?>? Changed;

    public void Open(long course)
    {
        if (engine() is not { } running) return;
        int status = running.ModuleFoldersOpen(course);
        var courses = Read<CoursesModel>();
        (_id, _course, _active, _editing, _discarded, Draft) =
            (course, courses?.Courses.FirstOrDefault(card => card.Id == course)?.DisplayName ?? "", status == Status.Ok, null, null, "");
        if (_active) Refresh();
        else Draw(builder.RefusedModules(_course, status, courses?.RecoveryBlocked == true));
    }

    /// <summary>The engine published something of this <see cref="EngineEventKind"/>.</summary>
    public void Published(int kind)
    {
        if (_active && kind == EngineEventKind.Courses) Refresh();
    }

    public void Close()
    {
        if (Shown is null) return;
        if (_active) engine()?.ModuleFoldersClose();
        _active = false;
        Draw(null);
    }

    /// <summary>Opens the field for the folder of a module. A plan on the screen is dropped, as on the Mac.</summary>
    public void Edit(long module)
    {
        if (Shown is not { CanChange: true } page || page.Modules.FirstOrDefault(row => row.Id == module) is not { } row) return;
        (_editing, Draft) = (module, row.Folder ?? "");
        Discard();
    }

    public void CancelEdit()
    {
        _editing = null;
        Discard();
    }

    public void Discard()
    {
        if (Shown?.Plan is { } plan) _discarded = plan.Id;
        Refresh();
    }

    public void Preview()
    {
        if (_editing is { } module && Draft.Trim() is { Length: > 0 } folder && Shown is { CanChange: true }) engine()?.ModuleFoldersPreview(module, folder);
    }

    /// <summary>The preview of going back to Moodle's layout.</summary>
    public void Restore(long module)
    {
        if (Shown is { CanChange: true }) engine()?.ModuleFoldersPreview(module, null);
    }

    /// <summary>The only place where files move: with the plan that is on the screen.</summary>
    public void Apply()
    {
        if (Shown is { CanChange: true, Plan: { } plan }) engine()?.ModuleFoldersApply(plan.Id);
    }

    public void DeleteRule(long module)
    {
        if (Shown is { CanChange: true }) engine()?.ModuleFoldersDeleteRule(module);
    }

    private void Refresh()
    {
        if (!_active || Read<ModuleFoldersModel>() is not { } model) return;
        if (model.Sheet is not { } sheet)
        {
            // Right after the command the engine may not have published the sheet yet.
            if (Shown is null) return;
            _active = false;
            Draw(null);
            return;
        }
        if (sheet.CourseId != _id) return;
        if (sheet.Plan is { } plan && plan.Id != _discarded && plan.ModuleId == _editing) _editing = null; // the folder is in the plan now
        Draw(builder.Build(sheet, _course, _editing, _discarded));
    }

    private void Draw(ModuleFoldersPage? page)
    {
        if (page == Shown) return;
        Shown = page;
        Changed?.Invoke(page);
    }

    private T? Read<T>() where T : class, IReadModel
    {
        try { return engine()?.Read<T>(0, out var model) == Status.Ok ? model : null; }
        catch (JsonException error) { Debug.WriteLine(error); return null; }
    }
}
