using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>Everything the window draws around the open page.</summary>
internal sealed record ShellContent(ShellModel Model, ShellPage Page, string Title, bool CanGoBack);

/// <summary>The main window without its window: the open page, and the engine's state while the window exists. UI thread only.</summary>
/// <param name="engine">Null until the engine runs, and with a Core that has none.</param>
internal sealed class ShellSession(Func<Engine?> engine, ShellModelBuilder builder)
{
    private readonly ShellRouter _router = new();
    private ShellModel.Source _source = new(null, null, null, null, null);
    private ShellModel? _model;
    private ShellContent? _shown;
    private bool _open;

    public event Action<ShellContent>? Changed;
    /// <summary>The page asked for, also when only the engine can show it.</summary>
    public ShellPage Page => _router.Page;

    public void Open()
    {
        _open = true;
        _shown = null;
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
            case EngineEventKind.SyncStatus or EngineEventKind.PendingChoices or EngineEventKind.RunEnded or EngineEventKind.News: break;
            case EngineEventKind.Courses: _source = _source with { Courses = Read<CoursesModel>(), Watchlist = Read<WatchlistModel>() }; break; // which lessons can still leave the list
            case EngineEventKind.Account: _source = _source with { Account = Read<AccountModel>(), Courses = Read<CoursesModel>(), Watchlist = Read<WatchlistModel>() }; break; // signing out forgets the courses and publishes the account alone
            case EngineEventKind.Settings: _source = _source with { Settings = Read<SettingsModel>() }; break;
            case EngineEventKind.Recordings: _source = _source with { Settings = Read<SettingsModel>(), Watchlist = Read<WatchlistModel>() }; break;
            default: return;
        }
        var (before, tray) = (_source.Tray, Read<TrayModel>());
        _source = _source with { Tray = tray };
        // A result that arrives with its course or What's New open is read there and then, as on the Mac (#933).
        if (kind == EngineEventKind.RunEnded) MarkNewsSeen();
        // The engine makes the news from all of these and has no event for them. The progress of a sync, ten times a second, does not change them.
        // One change raises several events: the same generation is the same document, which can be 2 MB.
        if ((kind != EngineEventKind.SyncStatus || before?.CanStop != tray?.CanStop || before?.LastSyncAt != tray?.LastSyncAt)
            && (_source.News is not { } news || tray is null || news.Generation < tray.Generation)) _source = _source with { News = Read<NewsModel>() };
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

    /// <summary>For the tour, which shows its pages without leaving them behind.</summary>
    public void Replace(ShellPage page)
    {
        _router.Replace(page);
        if (_open) Refresh(opens: false);
    }

    public void Back()
    {
        _router.Back(page => page != _shown?.Page && _model?.Shows(page) == true); // the same rule as CanGoBack below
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
            course.Name.Contains(wanted, StringComparison.CurrentCultureIgnoreCase) || course.ShortName.Contains(wanted, StringComparison.CurrentCultureIgnoreCase)
            || course.Label.Contains(wanted, StringComparison.CurrentCultureIgnoreCase))];
    }

    /// <param name="opens">False for the tour, which only walks past its pages.</param>
    private void Refresh(bool opens = true)
    {
        var model = builder.Build(_source);
        // The same lists as before compare equal, and so does the content below.
        if (_model is { } last)
        {
            if (last.Courses.SequenceEqual(model.Courses)) model = model with { Courses = last.Courses };
            if (last.Unsynced.SequenceEqual(model.Unsynced)) model = model with { Unsynced = last.Unsynced };
        }
        _model = model;
        // Never an empty window: a page whose course is gone gives way to Home, and comes back with it.
        var page = _model.Shows(_router.Page) ? _router.Page : ShellPage.Home;
        var content = new ShellContent(_model, page, builder.Title(page, _model), _router.CanGoBack(behind => behind != page && _model.Shows(behind)));
        if (content == _shown) return; // the progress of a sync, for example, is not in this window
        var before = _shown?.Page;
        _shown = content;
        if (opens && before != page) MarkNewsSeen();
        Changed?.Invoke(content);
    }

    /// <summary>Opening a course or What's New reads the last sync's file news (#384, #933). The engine keeps what was
    /// read and ignores a repeat, so this only says which page is open.</summary>
    private void MarkNewsSeen()
    {
        if (_shown?.Page is not { Kind: ShellPageKind.Course or ShellPageKind.News } page) return;
        engine()?.MarkFileNewsSeen(page.Kind == ShellPageKind.News ? 0 : page.CourseId);
    }

    private void ReadAll() => _source = new(Read<TrayModel>(), Read<CoursesModel>(), Read<NewsModel>(), Read<AccountModel>(), Read<SettingsModel>(), Read<WatchlistModel>());

    private T? Read<T>() where T : class, IReadModel
    {
        try { return engine()?.Read<T>(0, out var model) == Status.Ok ? model : null; }
        catch (JsonException error) { Debug.WriteLine(error); return null; }
    }
}
