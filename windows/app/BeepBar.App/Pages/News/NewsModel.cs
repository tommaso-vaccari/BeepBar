using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

internal enum NewsTab { All, Lessons, Files, Resolve }
/// <summary>The Mac's ActivityFilter. Pending choices are never filtered.</summary>
internal enum NewsFilter { All, New, Updated, Problems }
internal enum NewsTone { New, Neutral, Warning }

/// <summary>One of the ways out of a pending choice. Its place in the card is the index the engine wants.</summary>
internal sealed record NewsOption(string Title, string Subtitle);

/// <summary>A file that waits for the user's choice.</summary>
/// <param name="Path">Inside the courses folder, with «/».</param>
internal sealed record NewsCard(string Id, string Name, string Path, string Place, long? Hue, string Message, string? Detected, IReadOnlyList<NewsOption> Options)
{
    public bool Equals(NewsCard? other) => other is not null && Options.SequenceEqual(other.Options)
        && (Id, Name, Path, Place, Hue, Message, Detected) == (other.Id, other.Name, other.Path, other.Place, other.Hue, other.Message, other.Detected);
    public override int GetHashCode() => Id.GetHashCode(StringComparison.Ordinal);
}

/// <summary>A line of the list: the name of a day, or something that arrived on it.</summary>
internal abstract record NewsLine;
internal sealed record NewsDay(string Title, int Count) : NewsLine;
internal sealed record NewsRow(string Id, long CourseId, string Title, string Detail, bool IsLesson, string? Course, string? CourseName, long Hue,
    NewsTone Tone, string Status, string Time, bool Opens) : NewsLine
{
    /// <summary>What a click plays; null for a file or a notice.</summary>
    public string? LessonId { get; init; }
    /// <summary>What a click opens; null for a lesson or a notice.</summary>
    public string? FileId { get; init; }
}

/// <summary>What stands in for the list when it has no rows.</summary>
internal sealed record NewsEmpty(string Title, string Text, bool ShowsAll);

/// <summary>The page «Novità» in one language: the Mac's NewsScreen on the engine's read models.</summary>
/// <param name="Note">What BeepBar never does by itself, where the user decides.</param>
/// <param name="Locked">No choice can be made now: the engine refuses one while it syncs.</param>
internal sealed record NewsPage(NewsTab Tab, NewsFilter Filter, long Lessons, long Files, long ToResolve, string LastSync,
    IReadOnlyList<NewsCard> Cards, bool Locked, string? Problem, string? Note, IReadOnlyList<NewsLine> Lines, NewsEmpty? Empty)
{
    internal sealed record Source(NewsModel? News, PendingChoicesModel? Choices, CoursesModel? Courses, SettingsModel? Settings, TrayModel? Tray);
}

internal sealed class NewsBuilder(EngineText text)
{
    /// <param name="problem">The key of the text that says why the last choice was not carried out.</param>
    public NewsPage Build(NewsPage.Source source, NewsTab tab, NewsFilter filter, string? problem)
    {
        var (news, choices, courses, settings, tray) = source;
        var known = (courses?.Courses ?? []).ToDictionary(course => course.Id);
        string platform = EngineText.Platform(settings?.MoodleSite);
        bool unread = choices is null && tray?.PendingChoices > 0;
        if (unread) problem ??= "couldn_t_read_pending_choices_try_again_cfb935";
        NewsCard[] cards = tab is NewsTab.All or NewsTab.Resolve ? [.. (choices?.Items ?? []).Select(item => Card(item, known, platform))] : [];
        var items = news?.Items ?? [];
        NewsLine[] lines = [.. items.Where(item => IsIn(tab, item.Kind) && Passes(filter, item.Kind)).GroupBy(item => text.Local(item.Date).Date)
            .SelectMany(day => day.Select(item => (NewsLine)Row(item, known)).Prepend(new NewsDay(text.Day(day.First().Date), day.Count())))];
        return new NewsPage(tab, filter, news?.Counts.Lessons ?? 0, news?.Counts.Files ?? 0, choices?.Count ?? tray?.PendingChoices ?? 0,
            tray?.LastSyncAt is { } at ? text.Format("NewsLastSync", text.At(at)) : "",
            cards, IsLocked(tray, choices), problem is not null ? text[problem] : choices?.Feedback,
            tab == NewsTab.Resolve && cards.Length > 0 ? $"{text["the_remote_version_is_kept_separately_no_local_f_2b3c4e"]} {text["beepbar_never_moves_a_file_you_edited_or_deletes_120c40"]}" : null,
            lines, lines.Length > 0 || tab == NewsTab.Resolve && (cards.Length > 0 || unread) ? null : Empty(tab, filter, items, tray?.LastSyncAt is not null));
    }

    /// <summary>While a sync, another choice or a recovery runs the engine answers every choice with «busy».</summary>
    public static bool IsLocked(TrayModel? tray, PendingChoicesModel? choices) => tray is null || tray.CanStop || tray.ShellState == TrayShellState.Syncing || choices is { ResolvingId: not null } or { IsRecovering: true };

    private static bool IsIn(NewsTab tab, NewsItemsItemKind kind) => tab switch
    {
        NewsTab.All => true,
        NewsTab.Lessons => kind == NewsItemsItemKind.Lesson,
        NewsTab.Files => kind != NewsItemsItemKind.Lesson,
        _ => false,
    };

    private static bool Passes(NewsFilter filter, NewsItemsItemKind kind) => filter switch
    {
        NewsFilter.New => kind is NewsItemsItemKind.Added or NewsItemsItemKind.Lesson,
        NewsFilter.Updated => kind == NewsItemsItemKind.Updated,
        NewsFilter.Problems => kind == NewsItemsItemKind.Failed,
        _ => true,
    };

    private NewsRow Row(NewsItemsItem item, Dictionary<long, CoursesCourseCard> courses)
    {
        bool lesson = item.Kind == NewsItemsItemKind.Lesson;
        var course = courses.GetValueOrDefault(item.CourseId);
        var (tone, status) = item.Kind switch
        {
            NewsItemsItemKind.Lesson => (NewsTone.New, "new_lesson_6fb37f"),
            NewsItemsItemKind.Added => (NewsTone.New, "new_373317"),
            NewsItemsItemKind.Updated => (NewsTone.Neutral, "updated_75cedd"),
            NewsItemsItemKind.Moved => (NewsTone.Neutral, "moved_d4f931"),
            NewsItemsItemKind.Removed => (NewsTone.Neutral, "NewsRemoved"),
            _ => (NewsTone.Warning, "not_updated_ba2c4e"),
        };
        // «<courseId>/<file|moved|failed|failure|lesson>/<file or lesson id>»; the id can have slashes of its own.
        string[] parts = item.Id.Split('/', 3);
        string? target = parts.Length == 3 && parts[2].Length > 0 ? parts[2] : null;
        string? file = item.Kind is NewsItemsItemKind.Added or NewsItemsItemKind.Updated or NewsItemsItemKind.Moved ? target : null;
        // «Lezione 24» is the detail of a lesson; the boards have it in front of the title.
        return new NewsRow(item.Id, item.CourseId, lesson ? EngineText.Join(item.Detail, item.Title) : item.Title,
            lesson ? text.Weekday(item.Date) : item.Folder == item.Detail ? item.Detail : EngineText.Join(item.Folder, item.Detail),
            lesson, course?.ShortName, course?.DisplayName, course?.HueIndex ?? 0, tone, text[status], lesson && !text.IsToday(item.Date) ? text.Day(item.Date, inside: true) : text.When(item.Date),
            // A notice only leads to the page of its course, which the window has only for a synced one.
            lesson && target is not null || file is not null ? course is not null : course?.IsEnabled == true)
        {
            LessonId = lesson ? target : null, FileId = file,
        };
    }

    private NewsCard Card(PendingChoicesItemsItem item, Dictionary<long, CoursesCourseCard> courses, string platform)
    {
        string message = item.Kind switch
        {
            PendingChoicesItemsItemKind.Conflict => "NewsConflict",
            PendingChoicesItemsItemKind.RemoteRemoved => item.IsLocallyModified ? "it_is_no_longer_on_you_edited_it_55486e" : "it_is_no_longer_on_261744",
            PendingChoicesItemsItemKind.RemoteMoved => "NewsMoved",
            _ => "NewsReuploaded",
        };
        return new NewsCard(item.Id, item.Name, item.Path, EngineText.Join(item.Directory.Split('/')),
            item.CourseId is { } id && courses.TryGetValue(id, out var course) ? course.HueIndex : null, text.Format(message, platform),
            item.Kind == PendingChoicesItemsItemKind.Conflict ? text.Format("detected_76b9ee", text.Time(item.DetectedAt)) : null, // only a conflict, as on the Mac
            [.. item.Options.Select(option => Option(option, item.Kind))]);
    }

    /// <summary>The Mac's words, not the boards': the remote version replaces the local copy, which does not go to the Recycle Bin.</summary>
    private NewsOption Option(PendingChoicesItemsItemOptionsItem option, PendingChoicesItemsItemKind kind)
    {
        var (title, subtitle) = option switch
        {
            PendingChoicesItemsItemOptionsItem.KeepLocal => ("keep_mine_6abec4", "NewsKeepMineDetail"),
            PendingChoicesItemsItemOptionsItem.UseRemote => ("use_remote_fe666c", "replaces_the_local_copy_3401ff"),
            PendingChoicesItemsItemOptionsItem.MoveMine => ("move_my_version_14cfed", "with_your_edits_numbered_if_the_name_is_taken_bc501d"),
            PendingChoicesItemsItemOptionsItem.LeaveHere => ("leave_it_here_e16a63", "updates_will_arrive_here_1a6f1c"),
            PendingChoicesItemsItemOptionsItem.Keep => ("keep_0b7ec8", "NewsKeepDetail"),
            PendingChoicesItemsItemOptionsItem.ReplaceNewCopy => ("replace_the_new_copy_with_my_version_22c052", "the_new_copy_goes_to_the_trash_463d29"),
            PendingChoicesItemsItemOptionsItem.KeepBoth => ("keep_both_03eabe", "yours_stays_as_it_is_no_longer_synced_34b689"),
            _ when kind == PendingChoicesItemsItemKind.RemoteReuploaded => ("move_mine_to_the_trash_d82342", "the_new_copy_stays_be279d"),
            _ => ("move_to_the_trash_e8c9c4", "you_can_recover_it_from_the_trash_e0c15a"),
        };
        return new NewsOption(text[title], text[subtitle]);
    }

    private NewsEmpty Empty(NewsTab tab, NewsFilter filter, NewsItemsItem[] items, bool synced) => tab switch
    {
        NewsTab.Resolve => new(text["nothing_to_resolve_c42dda"], "", false),
        NewsTab.Lessons when !items.Any(item => item.Kind == NewsItemsItemKind.Lesson) => new(text["no_new_lessons_6ed3a3"], text["new_available_lessons_will_show_up_here_62500b"], false),
        _ when items.Length > 0 => new(text.Format("nothing_under_fef367", filter == NewsFilter.All ? text[Key(tab)] : text[Key(filter)]), "", true),
        _ when synced => new(text["no_courses_with_new_materials_438cd2"], text["everything_was_already_up_to_date_0f21d2"], false),
        _ => new(text["no_recent_sync_070273"], text["materials_from_the_last_sync_will_show_up_here_dc0f48"], false),
    };

    public static string Key(NewsTab tab) => tab switch { NewsTab.All => "all_cdafc0", NewsTab.Lessons => "lessons_fd7e5a", NewsTab.Files => "files_b9bd97", _ => "to_resolve_64ceef" };
    public static string Key(NewsFilter filter) => filter switch { NewsFilter.All => "all_b71433", NewsFilter.New => "new_8a5281", NewsFilter.Updated => "updated_585c10", _ => "problems_1ac54f" };
}
