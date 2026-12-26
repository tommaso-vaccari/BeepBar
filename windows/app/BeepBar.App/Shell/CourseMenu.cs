using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>What the menus of a course can do now.</summary>
/// <param name="Place">Its folder as the user knows it, null without a courses folder.</param>
/// <param name="CanChange">Rename, stop syncing and module folders: the engine ignores them otherwise (the Mac's CourseMenuPolicy).</param>
internal sealed record CourseActions(long Id, string ShortName, string Name, long Hue, string Folder, string? Place, bool CanReveal, bool CanSync, bool CanChange);

/// <summary>«Rinomina la cartella di NAML».</summary>
internal sealed record CourseRename(string Title, string Folder, string? Problem, bool IsBusy, bool CanRename);

/// <summary>The menus of the courses without their controls (#483). Nothing is read until one opens. UI thread only.</summary>
/// <param name="engine">Null until the engine runs, and with a Core that has none.</param>
/// <param name="home">The user's own folder.</param>
/// <param name="show">Shows a folder, given by its full path, in Explorer.</param>
/// <param name="browse">Opens an address in the user's browser.</param>
internal sealed class CourseMenuSession(Func<Engine?> engine, Func<string, string> text, string home, Action<string, bool> show, Action<string> browse)
{
    private long _id;
    private string _folder = "";
    private string? _refused;
    /// <summary>A failure of before the question opened, which the engine keeps.</summary>
    private string? _old;
    private bool _wasBusy;

    /// <summary>Null when no rename is open.</summary>
    public CourseRename? Renaming { get; private set; }

    /// <summary>What an open question shows may have changed.</summary>
    public event Action? Changed;

    /// <summary>The engine published something of this <see cref="EngineEventKind"/>.</summary>
    public void Published(int kind)
    {
        if (Changed is null || kind is not (EngineEventKind.SyncStatus or EngineEventKind.RunEnded or EngineEventKind.Courses or EngineEventKind.Account or EngineEventKind.Settings)) return;
        if (Renaming is not null) Refresh();
        Changed();
    }

    /// <summary>Null for a course the engine does not have.</summary>
    public CourseActions? Actions(long id) => Actions(id, Read<CoursesModel>());

    private CourseActions? Actions(long id, CoursesModel? courses)
    {
        if (courses?.Courses.FirstOrDefault(card => card.Id == id) is not { } card) return null;
        var (tray, root) = (Read<TrayModel>(), Read<SettingsModel>()?.RootPath);
        bool syncing = tray is null or { CanStop: true } or { Icon: TrayIcon.Syncing or TrayIcon.Cancelling };
        return new(id, card.ShortName, card.DisplayName, card.HueIndex, card.Folder,
            root is { Length: > 0 } && card.Folder.Length > 0 ? CourseBuilder.Short(Path.Combine(root, card.Folder), home) : null, CourseFiles.Find(root, card.Folder, "") is not null,
            card.IsEnabled && TrayState.CanSync(tray),
            !syncing && courses is { IsLoading: false, RecoveryBlocked: false, RenamingCourseId: null, Freshness: CoursesFreshness.Current });
    }

    public void Reveal(long id)
    {
        if (CourseFiles.Find(Read<SettingsModel>()?.RootPath, Actions(id)?.Folder, "") is { } folder) show(Path.TrimEndingDirectorySeparator(folder), false);
    }

    /// <summary>What the menu can do with the lessons, null without an archive to ask.</summary>
    public CourseRecordings? Lessons(long id) => Read<CourseModel>(id)?.Recordings is { IsEnabled: true, HasArchive: true } archive ? archive : null;
    public void RefreshLessons(long id) => engine()?.RefreshRecordings(id, force: true);
    public void MarkAll(long id, bool done) => engine()?.SetAllLessonsDone(id, done);

    public void Sync(long id) => engine()?.SyncCourse(id);
    public void OpenSite(long id)
    {
        if (MoodleSites.Of(engine()).With(Read<SettingsModel>()?.MoodleSite) is { } site) browse($"{site.Home}/course/view.php?id={id}");
    }

    public void SetColour(long id, int hue)
    {
        if (Actions(id) is { } course && course.Hue != hue) engine()?.SetCourseColor(id, hue);
    }

    /// <summary>After the question. False when the engine would not listen now.</summary>
    public bool SetSynced(long id, bool synced)
    {
        if (engine() is not { } running || Actions(id) is not { CanChange: true } || running.SetCourseEnabled(id, synced) != Status.Ok) return false;
        if (synced) running.SyncAll(); // its files are what the user turned it on for
        return true;
    }

    // ----- Rename -----

    public void OpenRename(long id)
    {
        var courses = Read<CoursesModel>();
        if (Actions(id, courses) is not { } course) return;
        (_id, _folder, _refused, _old, _wasBusy) = (id, course.Folder, null, Failure(courses, id), false);
        Refresh();
    }

    public void CloseRename() => Renaming = null;

    public void SubmitRename(string name)
    {
        if (Renaming is not { CanRename: true } || name.Trim() is not { Length: > 0 } wanted || engine() is not { } running) return;
        if (wanted == _folder) { CloseRename(); return; }
        _old = null;
        _refused = running.RenameCourseFolder(_id, wanted) switch
        {
            Status.Ok => null,
            Status.InvalidArgument => text("invalid_folder_name_30a4c5"),
            _ => text("rename_failed_cf5a5c"),
        };
        Refresh();
    }

    private void Refresh()
    {
        var courses = Read<CoursesModel>();
        var (course, busy, failure) = (Actions(_id, courses), courses?.RenamingCourseId == _id, Failure(courses, _id));
        if (busy || failure != _old) _old = null; // from here on the engine speaks of this rename
        bool moved = course?.Folder != _folder || _wasBusy && !busy && failure is null;
        _wasBusy = busy;
        Renaming = course is null || moved ? null
            : new(string.Format(System.Globalization.CultureInfo.CurrentCulture, text("rename_s_folder_9c0ba8"), course.ShortName), _folder, busy ? null : _refused ?? (failure == _old ? null : failure), busy, course.CanChange);
    }

    private static string? Failure(CoursesModel? courses, long id) => courses?.RenameErrors.FirstOrDefault(error => error.CourseId == id)?.Message;

    private T? Read<T>(long argument = 0) where T : class, IReadModel
    {
        try { return engine()?.Read<T>(argument, out var model) == Status.Ok ? model : null; }
        catch (JsonException error) { Debug.WriteLine(error); return null; }
    }
}
