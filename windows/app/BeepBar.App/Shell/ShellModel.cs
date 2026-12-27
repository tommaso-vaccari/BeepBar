using System.Globalization;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>A course in the navigation. <see cref="New"/> counts lessons and files.</summary>
/// <param name="Name">In full, with the archive code and the year: two editions of a course differ only in that.</param>
/// <param name="Title">Without them, for what is seen.</param>
internal sealed record ShellCourse(long Id, string ShortName, string Name, string Title, long Hue, long New)
{
    /// <summary>What the search list shows.</summary>
    public override string ToString() => Name;
}

/// <summary>The sync in one line, for the command bar and the account card.</summary>
internal sealed record ShellSync(PanelTone Tone, string Line, bool ShowsStop, bool ButtonEnabled);

/// <summary>What the main window shows around its pages, in one language: the Mac's sidebar and toolbar on the engine's read models.</summary>
internal sealed record ShellModel(ShellSync Sync, IReadOnlyList<ShellCourse> Courses, IReadOnlyList<ShellCourse> Unsynced, bool HasWatchlist,
    long News, long ToResolve, string AccountName, string Initials, long ToWatch, long NewFiles,
    long InWatchlist = 0, string? LeftToWatch = null)
{
    internal sealed record Source(TrayModel? Tray, CoursesModel? Courses, NewsModel? News, AccountModel? Account, SettingsModel? Settings, WatchlistModel? Watchlist = null);

    /// <summary>Whether a page still has something to show: a course may have left, or stopped syncing, while it was open.</summary>
    public bool Shows(ShellPage page) => page.Kind switch
    {
        ShellPageKind.Course => Courses.Any(course => course.Id == page.CourseId),
        ShellPageKind.Watchlist or ShellPageKind.Lesson => HasWatchlist,
        _ => true,
    };
}

internal sealed class ShellModelBuilder(EngineText text)
{
    public ShellModel Build(ShellModel.Source source)
    {
        var (tray, courses, news, account, settings, watchlist) = source;
        var fresh = (tray?.Courses ?? []).ToDictionary(course => course.CourseId, course => course.NewCount);
        ShellCourse Course(CoursesCourseCard card) => new(card.Id, card.ShortName, card.DisplayName, card.Title, card.HueIndex, fresh.GetValueOrDefault(card.Id));
        string? name = account is { State: not AccountState.NotConnected, DisplayName: { Length: > 0 } known } ? known : null;
        return new ShellModel(Sync(tray), [.. (courses?.Courses ?? []).Where(card => card.IsEnabled).Select(Course)],
            [.. (courses?.Courses ?? []).Where(card => !card.IsEnabled).Select(Course)],
            settings?.MoodleSite is null or "polimi" && settings?.Recordings.IsEnabled != false, // the only university with recordings
            news?.Counts.All ?? 0, tray?.PendingChoices ?? 0, name ?? text["not_signed_in_240613"], Initials(name), tray?.ToWatchTotal ?? 0, tray?.NewFilesTotal ?? 0,
            watchlist?.Lessons.Length ?? 0, watchlist?.RemainingText);
    }

    public (string Title, string Subtitle) Header(ShellPage page, ShellModel model) => page.Kind switch
    {
        ShellPageKind.Home => (text["home_e1cbe5"], EngineText.Join(text.Today(),
            model.ToWatch == 0 ? null : text.Plural("1_lesson_to_watch_b498f1", "lessons_to_watch_b3e20a", model.ToWatch),
            model.NewFiles == 0 ? null : text.Files(model.NewFiles))),
        ShellPageKind.Watchlist => (text["watchlist_c24fbf"], EngineText.Join(model.InWatchlist == 0 ? null : text.Plural("1_lesson_da350c", "lesson_a80e31_other", model.InWatchlist), model.LeftToWatch)),
        ShellPageKind.News => (text["what_s_new_4e976d"], EngineText.Join(
            model.News == 0 ? null : text.Format("since_the_last_sync_3bfdfd", model.News), model.ToResolve == 0 ? null : text.Format("to_resolve_ab4342", model.ToResolve))),
        ShellPageKind.Settings => (text["settings_456822"], ""),
        _ => model.Courses.FirstOrDefault(course => course.Id == page.CourseId) is { } open ? (open.ShortName, open.Title) : ("", ""),
    };

    /// <summary>The Mac's ShellSyncPresentation. Its owner keeps the dot yellow while files wait for a choice, where the boards have it green.</summary>
    private ShellSync Sync(TrayModel? tray)
    {
        if (tray is null) return new ShellSync(PanelTone.None, "", false, false);
        bool stopping = tray.Icon == TrayIcon.Cancelling;
        if (stopping || tray.CanStop || tray.ShellState == TrayShellState.Syncing)
            return new ShellSync(PanelTone.Syncing, text["syncing_bfe8ff"], true, tray.CanStop && !stopping);
        string updated = tray.LastSyncAt is { } at ? text.IsToday(at) ? text.Format("updated_at_bb14b1", text.Time(at)) : text.Format("updated_e40ca5", text.When(at)) : text["not_synced_yet_a749df"];
        var (tone, line) = tray.ShellState switch
        {
            TrayShellState.Pending => (PanelTone.Warning, updated),
            TrayShellState.Webeep => (PanelTone.Warning, text["webeep_sign_in_expired_c25ad5"]),
            TrayShellState.Offline => (PanelTone.Paused, text["offline_retrying_9d3a98"]),
            TrayShellState.Saver => (PanelTone.Paused, text["paused_data_saver_6018c6"]),
            TrayShellState.Incomplete => (PanelTone.Warning,
                text["incomplete_e08525"] + (tray.NextAutomaticRun is { } next ? text.Format("retrying_at_7a13d5", text.Clock(next)) : "")),
            TrayShellState.Nofolder => (PanelTone.Warning, text["folder_missing_14c4f9"]),
            _ => (PanelTone.Ok, updated),
        };
        return new ShellSync(tone, line, false, TrayState.CanSync(tray));
    }

    /// <summary>«FZ»: the first letters of the first and the last name.</summary>
    internal static string Initials(string? name)
    {
        string[] words = name?.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries) ?? [];
        if (words.Length == 0) return "";
        string First(string word) => StringInfo.GetNextTextElement(word).ToUpperInvariant();
        return words.Length == 1 ? First(words[0]) : First(words[0]) + First(words[^1]);
    }
}
