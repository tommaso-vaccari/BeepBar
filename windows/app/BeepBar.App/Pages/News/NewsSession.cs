using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>The page «Novità» without its controls: reads the engine while the page is open and passes the choices on. UI thread only.</summary>
/// <param name="engine">Null until the engine runs, and with a Core that has none.</param>
/// <param name="reveal">Shows a file, given by its full path, in Explorer.</param>
/// <param name="doubleClick">How long the second click of a double click can take.</param>
internal sealed class NewsSession(Func<Engine?> engine, NewsBuilder builder, Action<ShellPage> go, Action<string> reveal, TimeProvider time, TimeSpan doubleClick)
{
    private const string Busy = "NewsBusy", Failed = "couldn_t_carry_out_the_choice_no_file_was_overwr_98dcf7";
    private static readonly NewsPage.Source Nothing = new(null, null, null, null, null);

    private NewsPage.Source _source = Nothing;
    private Action<NewsPage>? _draw;
    private NewsTab _tab;
    private NewsFilter _filter;
    public NewsTab Tab => _tab;
    public NewsFilter Filter => _filter;
    private string? _problem;
    private NewsPage? _shown;
    /// <summary>The last click on an option, or the last time the options moved.</summary>
    private long _touched;

    /// <param name="draw">Gets the page now and whenever it changes, until <see cref="Close"/>.</param>
    public void Open(Action<NewsPage> draw)
    {
        _draw = draw;
        ReadAll();
        Refresh();
    }

    private void ReadAll() => _source = new(Read<NewsModel>(), Read<PendingChoicesModel>(), Read<CoursesModel>(), Read<SettingsModel>(), Read<TrayModel>());

    /// <summary>As on the Mac, the page opens again on everything.</summary>
    public void Close() => (_draw, _source, _tab, _filter, _problem, _shown) = (null, Nothing, NewsTab.All, NewsFilter.All, null, null);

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
                if (NewsBuilder.IsLocked(before, _source.Choices) == NewsBuilder.IsLocked(tray, _source.Choices) && before?.LastSyncAt == tray?.LastSyncAt) return;
                break;
            case EngineEventKind.RunEnded or EngineEventKind.News or EngineEventKind.Recordings: break;
            case EngineEventKind.PendingChoices:
                _source = _source with { Choices = Read<PendingChoicesModel>() };
                if (_problem == Busy) _problem = null; // what it was busy with may be this
                break;
            case EngineEventKind.Courses:
                _source = _source with { Courses = Read<CoursesModel>() };
                if (_problem == Busy) _problem = null;
                break;
            // Signing out forgets the news and publishes the account alone.
            case EngineEventKind.Account: ReadAll(); break;
            case EngineEventKind.Settings: ReadAll(); break; // in another language the engine writes other texts
            default: return;
        }
        // The engine makes the news from all of these and has no event for them. One change raises several events: the same
        // generation is the same document, which can be 2 MB.
        if (_source.News is not { } news || tray is null || news.Generation < tray.Generation) _source = _source with { News = Read<NewsModel>() };
        _source = _source with { Tray = tray };
        Refresh();
    }

    /// <summary>The window came to the front: «today» may be another day by now.</summary>
    public void Activated(bool active)
    {
        IsActive = active;
        if (!active || _draw is null) return;
        if (_source.Choices is null) _source = _source with { Choices = Read<PendingChoicesModel>() }; // could not be read before
        Refresh();
    }

    /// <summary>False while another window has the keyboard, which a redraw must not take.</summary>
    public bool IsActive { get; private set; } = true;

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
    /// <para>A settled card goes at once and the next one takes its place, with the same options where the pointer is. So the
    /// clicks of one burst count as one, and none counts right after the options moved. The Mac keeps the settled card there,
    /// dead to clicks, while it leaves.</para>
    /// </summary>
    public void Resolve(NewsCard card, int option)
    {
        if (NewsBuilder.IsLocked(_source.Tray, _source.Choices) || engine() is not { } live) return;
        bool sameBurst = time.GetElapsedTime(_touched) < doubleClick;
        _touched = time.GetTimestamp();
        if (sameBurst) return;
        // The file can have changed since the card was drawn, and then the card says something else.
        _source = _source with { Choices = Read<PendingChoicesModel>() };
        if (!builder.Build(_source, NewsTab.Resolve, NewsFilter.All, null).Cards.Contains(card)) { _problem = null; Refresh(); return; }
        int status = live.ResolveChoice(card.Id, option);
        _problem = status switch
        {
            Status.Ok or Status.NotFound => null, // not found: settled meanwhile
            Status.Busy => Busy,
            _ => Failed,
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
        string root = Path.GetFullPath(folder);
        if (!Path.EndsInDirectorySeparator(root)) root += Path.DirectorySeparatorChar; // the root of a drive has one already
        string file = Path.GetFullPath(Path.Combine(root, card.Path));
        if (file.StartsWith(root, StringComparison.OrdinalIgnoreCase)) reveal(file);
    }

    private void Refresh()
    {
        if (_draw is null) return;
        var (before, page) = (_shown, builder.Build(_source, _tab, _filter, _problem));
        _shown = page;
        _draw(page);
        // After the drawing, which can take longer than a double click. Another list can scroll the cards too.
        if (before is null || before.Problem != page.Problem || !before.Cards.SequenceEqual(page.Cards) || !before.Lines.SequenceEqual(page.Lines)) _touched = time.GetTimestamp();
    }

    private T? Read<T>() where T : class, IReadModel
    {
        try { return engine()?.Read<T>(0, out var model) == Status.Ok ? model : null; }
        catch (JsonException error) { Debug.WriteLine(error); return null; }
    }
}
