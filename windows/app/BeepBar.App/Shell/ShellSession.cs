using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>Everything the window draws around the open page.</summary>
internal sealed record ShellContent(ShellModel Model, ShellPage Page, string Title, string Subtitle, bool CanGoBack);

/// <summary>The main window without its window: the open page, and the engine's state while the window exists. UI thread only.</summary>
/// <param name="engine">Null until the engine runs, and with a Core that has none.</param>
internal sealed class ShellSession(Func<Engine?> engine, ShellModelBuilder builder)
{
    private readonly ShellRouter _router = new();
    private ShellModel.Source _source = new(null, null, null, null, null);
    private ShellModel? _model;
    private bool _open;

    public event Action<ShellContent>? Changed;

    public void Open()
    {
        _open = true;
        ReadAll();
        Refresh();
    }

    public void Close() => _open = false;

    /// <summary>The engine published something of this <see cref="EngineEventKind"/>. Only what it can have changed is read: the progress of a sync arrives ten times a second.</summary>
    public void Published(int kind)
    {
        if (!_open) return;
        switch (kind)
        {
            case EngineEventKind.SyncStatus or EngineEventKind.PendingChoices: break;
            case EngineEventKind.Courses: _source = _source with { Courses = Read<CoursesModel>() }; break;
            case EngineEventKind.News: _source = _source with { News = Read<NewsModel>() }; break;
            case EngineEventKind.Account: _source = _source with { Account = Read<AccountModel>() }; break;
            case EngineEventKind.Settings: _source = _source with { Settings = Read<SettingsModel>() }; break;
            default: return;
        }
        _source = _source with { Tray = Read<TrayModel>() };
        Refresh();
    }

    /// <summary>The engine started after the window opened.</summary>
    public void EngineStarted()
    {
        if (_open) Open();
    }

    public void Go(ShellPage page)
    {
        _router.Go(page);
        if (_open) Refresh();
    }

    public void Back()
    {
        _router.Back(page => _model?.Shows(page) == true);
        if (_open) Refresh();
    }

    /// <summary>Ctrl+4 to Ctrl+9: a course by its place in the navigation.</summary>
    public void OpenCourse(int position)
    {
        if (_model?.Courses.ElementAtOrDefault(position) is { } course) Go(ShellPage.Course(course.Id));
    }

    /// <summary>The courses whose name has the text in it. Lessons and files join with their pages (#481, #482).</summary>
    public IReadOnlyList<ShellCourse> Search(string query)
    {
        string wanted = query.Trim();
        return wanted.Length == 0 ? [] : [.. (_model?.Courses ?? []).Where(course =>
            course.Name.Contains(wanted, StringComparison.CurrentCultureIgnoreCase) || course.ShortName.Contains(wanted, StringComparison.CurrentCultureIgnoreCase))];
    }

    private void Refresh()
    {
        _model = builder.Build(_source);
        // Never an empty window: a page whose course is gone gives way to Home, and comes back with it.
        var page = _model.Shows(_router.Page) ? _router.Page : ShellPage.Home;
        var (title, subtitle) = builder.Header(page, _model);
        Changed?.Invoke(new ShellContent(_model, page, title, subtitle, _router.CanGoBack));
    }

    private void ReadAll() => _source = new(Read<TrayModel>(), Read<CoursesModel>(), Read<NewsModel>(), Read<AccountModel>(), Read<SettingsModel>());

    private T? Read<T>() where T : class, IReadModel
    {
        try { return engine()?.Read<T>(0, out var model) == Status.Ok ? model : null; }
        catch (JsonException error) { Debug.WriteLine(error); return null; }
    }
}
