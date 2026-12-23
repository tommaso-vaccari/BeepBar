using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>The page «Novità» without its controls: reads the engine while the page is open and passes the choices on. UI thread only.</summary>
/// <param name="engine">Null until the engine runs, and with a Core that has none.</param>
/// <param name="reveal">Shows a file, given by its full path, in Explorer.</param>
internal sealed class NewsSession(Func<Engine?> engine, NewsBuilder builder, Action<ShellPage> go, Action<string> reveal)
{
    private static readonly NewsPage.Source Nothing = new(null, null, null, null, null);

    private NewsPage.Source _source = Nothing;
    private Action<NewsPage>? _draw;
    private NewsTab _tab;
    private NewsFilter _filter;
    private string? _problem;

    /// <param name="draw">Gets the page now and whenever it changes, until <see cref="Close"/>.</param>
    public void Open(Action<NewsPage> draw)
    {
        _draw = draw;
        _source = new(Read<NewsModel>(), Read<PendingChoicesModel>(), Read<CoursesModel>(), Read<SettingsModel>(), Read<TrayModel>());
        Refresh();
    }

    /// <summary>As on the Mac, the page opens again on everything.</summary>
    public void Close() => (_draw, _source, _tab, _filter, _problem) = (null, Nothing, NewsTab.All, NewsFilter.All, null);

    /// <summary>The engine published something of this <see cref="EngineEventKind"/>.</summary>
    public void Published(int kind)
    {
        if (_draw is null) return;
        var before = _source.Tray;
        var tray = Read<TrayModel>();
        switch (kind)
        {
            // The progress of a sync arrives ten times a second, and is not on this page.
            case EngineEventKind.SyncStatus:
                if (NewsBuilder.IsLocked(before) == NewsBuilder.IsLocked(tray) && before?.LastSyncAt == tray?.LastSyncAt) return;
                break;
            case EngineEventKind.RunEnded or EngineEventKind.News: _source = _source with { News = Read<NewsModel>() }; break;
            case EngineEventKind.PendingChoices: _source = _source with { Choices = Read<PendingChoicesModel>() }; break;
            case EngineEventKind.Courses: _source = _source with { Courses = Read<CoursesModel>() }; break;
            case EngineEventKind.Settings: _source = _source with { Settings = Read<SettingsModel>() }; break;
            default: return;
        }
        _source = _source with { Tray = tray };
        Refresh();
    }

    /// <summary>The engine started after the page opened.</summary>
    public void EngineStarted()
    {
        if (_draw is { } draw) Open(draw);
    }

    public void Show(NewsTab tab)
    {
        _tab = tab;
        Refresh();
    }

    public void SetFilter(NewsFilter filter)
    {
        _filter = filter;
        Refresh();
    }

    public void ShowAll()
    {
        (_tab, _filter) = (NewsTab.All, NewsFilter.All);
        Refresh();
    }

    /// <summary>
    /// Carries out one option of a choice: the only thing on this page that can touch a file, and only for the option that was
    /// clicked. The card stays until the engine says that the choice is settled.
    /// </summary>
    public void Resolve(NewsCard card, int option)
    {
        if (NewsBuilder.IsLocked(_source.Tray) || engine() is not { } live) return;
        int status = live.ResolveChoice(card.Id, option);
        _problem = status switch
        {
            Status.Ok or Status.NotFound => null, // not found: settled meanwhile
            Status.Busy => "NewsBusy",
            _ => "couldn_t_carry_out_the_choice_no_file_was_overwr_98dcf7",
        };
        if (status == Status.NotFound) _source = _source with { Choices = Read<PendingChoicesModel>() };
        Refresh();
    }

    public void OpenCourse(NewsRow row)
    {
        if (row.Opens) go(ShellPage.Course(row.CourseId));
    }

    public void Reveal(NewsCard card)
    {
        if (_source.Settings?.RootPath is not { Length: > 0 } folder) return;
        string root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(folder)) + Path.DirectorySeparatorChar, file = Path.GetFullPath(Path.Combine(root, card.Path));
        if (file.StartsWith(root, StringComparison.OrdinalIgnoreCase)) reveal(file);
    }

    private void Refresh() => _draw?.Invoke(builder.Build(_source, _tab, _filter, _problem));

    private T? Read<T>() where T : class, IReadModel
    {
        try { return engine()?.Read<T>(0, out var model) == Status.Ok ? model : null; }
        catch (JsonException error) { Debug.WriteLine(error); return null; }
    }
}
