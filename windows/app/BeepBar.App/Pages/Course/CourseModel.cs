using System.Globalization;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

internal enum LessonFilter { ToDo, All }
internal enum FileFilter { All, New, Mine }
internal enum FileSort { Name, Date, Size }
/// <remarks>The numbers are in the file of the preferences.</remarks>
internal enum CourseFileLayout { List, Icons, Columns, Gallery }

/// <summary>What the user chose on the page. It lasts as long as the page is open, as on the Mac.</summary>
/// <param name="Folded">The folders that are closed, by their path.</param>
/// <param name="OldestFirst">The order of the lessons, null for the usual one of the filter.</param>
internal sealed record CourseChoices(LessonFilter Lessons = LessonFilter.ToDo, FileFilter Files = FileFilter.All, FileSort Sort = FileSort.Name, bool Descending = false, bool Excluded = false, bool? OldestFirst = null)
{
    public Values<string> Folded { get; init; } = new(["Esami"]);
    public CourseFileLayout FileLayout { get; init; }
    public string FileFolder { get; init; } = "";
    /// <summary>What is on screen: the excluded files are always in the list.</summary>
    public CourseFileLayout ShownLayout => Excluded ? CourseFileLayout.List : FileLayout;
    /// <summary>The lessons that were ticked here, which stay in sight.</summary>
    public Values<string> Ticked { get; init; } = new([]);
}

/// <summary>What is under way with a file of the page, besides what the engine tells.</summary>
/// <param name="Renaming">The file whose name is a field, by its id.</param>
/// <param name="IsListing">The engine was asked for the files.</param>
/// <param name="Refused">The status of a command that the engine did not take.</param>
/// <param name="Hidden">A failure that the user has put away.</param>
/// <param name="Old">A failure that was there before the page opened, maybe of another course.</param>
internal sealed record CourseEdits(string? Renaming = null, bool IsListing = false, int Refused = Status.Ok, CourseMaterialsStatusProblem? Hidden = null, CourseMaterialsStatusProblem? Old = null, CourseEdits.Done? Last = null)
{
    /// <param name="FileId">The file that went to the Recycle Bin, null for any other action.</param>
    internal sealed record Done(string Text, string? FileId);
}

/// <summary>What the button of the message does.</summary>
internal enum CourseToastAction { None, Undo, DownloadAgain }

/// <summary>What has just been done to a file.</summary>
internal sealed record CourseToast(string Text, CourseToastAction Action, bool IsTrash);

/// <param name="Meta">«10 da guardare · ~15 h», «14 di 24 fatte», the folder.</param>
/// <param name="Play">«Riprendi la lezione 15», null without a lesson to play.</param>
internal sealed record CourseCover(string Title, long Hue, CourseCountsStatus? Status, string? StatusText, Values<string> Meta, string? Play, string? Mark, string ShortName = "");

/// <summary>A line of the list of lessons: a week, when it has no <paramref name="Id"/>, or a lesson.</summary>
/// <param name="Amount">«1 da fare» of a week; «36 min rimasti» or «1 h 31» of a lesson.</param>
internal sealed record CourseLessonRow(string? Id, string Title, string Detail, string Amount, double? Progress, bool IsDone, bool HasCheckbox, bool InWatchlist)
{
    public bool CanCheck { get; init; }
    public bool CanPlay { get; init; }
    /// <summary>It came with a Webex link, and can be deleted.</summary>
    public bool IsAdded { get; init; }
}

/// <summary>A line of the list of files: a folder, when it has no <paramref name="Id"/>, or a file.</summary>
/// <param name="Path">Inside the folder of the course.</param>
internal sealed record CourseFileRow(string? Id, string Path, string Name, int Depth, bool IsOpen, string Badge, CourseMaterialState State, string Time, string Size, string Note)
{
    /// <summary>The engine's file kind, when this row came from a course material.</summary>
    public CourseMaterialIconKey? IconKey { get; init; }
    /// <summary>Its name is a field. The text is in the session: here it would draw the row again at every letter.</summary>
    public bool IsRenaming { get; init; }
    /// <summary>Under the name of an excluded file.</summary>
    public string Detail { get; init; } = "";
    /// <summary>A picture of the file is of one state of it.</summary>
    public (DateTimeOffset Modified, long Bytes) Version { get; init; }
    public bool IsAway => State is CourseMaterialState.Excluded or CourseMaterialState.Trashed;
}

/// <summary>A folder of the view in columns, with what is directly in it.</summary>
internal sealed record CourseColumn(string Folder, Values<CourseFileRow> Files);

/// <param name="Sentence">What to do, under what is missing.</param>
internal sealed record CourseEmpty(string Title, string? Sentence);

/// <param name="OffersFolder">The engine did not list the files, which are in their folder all the same.</param>
/// <summary>The page of a course in one language: the Mac's CourseScreen on the engine's read models.</summary>
internal sealed record CoursePage(CourseChoices Choices, CourseCover Cover,
    bool ShowsLessons, string LessonsNote, bool LessonsLoading, Values<CourseLessonRow> Lessons, CourseEmpty? LessonsEmpty, bool NeedsSignIn,
    string FilesNote, bool FilesLoading, Values<CourseFileRow> Files, string? FilesEmpty, bool OffersFolder, string Footer, string? ExcludedLink, Values<CourseFileRow> Excluded, string? Problem)
{
    /// <summary>The engine takes an action on a file: one at a time.</summary>
    public bool CanEdit { get; init; }
    public CourseToast? Toast { get; init; }
    /// <summary>Over the footer: the excluded files that the site has updated since.</summary>
    public Values<string> ExcludedUpdates { get; init; } = new([]);
    /// <summary>From the course to the open folder, whose rows are <see cref="Files"/> too. Empty in every other view.</summary>
    public Values<CourseColumn> Columns { get; init; } = new([]);
    /// <summary>Over the lessons that are there: what the archive waits for.</summary>
    public string? LessonsNotice { get; init; }
    public string? LessonsProblem { get; init; }
    public bool IsSigningIn { get; init; }
    public bool CanAddLesson { get; init; }
    public bool OldestFirst { get; init; }

    internal sealed record Source(CourseModel? Course, TrayModel? Tray, SettingsModel? Settings);
}

/// <param name="home">The user's own folder.</param>
internal sealed class CourseBuilder(EngineText text, string home)
{
    public string this[string key] => text[key];

    /// <summary>Null for a course the engine does not have.</summary>
    public CoursePage? Build(CoursePage.Source source, CourseChoices choices, CourseEdits? edits = null, string? lessonsProblem = null)
    {
        if (source.Course is not { } model) return null;
        edits ??= new();
        var archive = model.Recordings;
        bool signedOut = archive.Access == CourseRecordingsAccess.NeedsSignIn, signingIn = archive.Access == CourseRecordingsAccess.SigningIn;
        bool oldest = choices.OldestFirst ?? choices.Lessons == LessonFilter.ToDo;
        // Without a problem the list that is not here yet is about to be read (RecordingsPresentation.courseContent).
        bool reading = archive is { HasArchive: true, IsListed: false } && (archive.IsLoading || archive is { Access: CourseRecordingsAccess.Ready, Problem: null });
        var lessons = Lessons(model, choices, oldest);
        var all = model.Files.Where(file => !CourseFiles.IsClutter(file.Path)).ToArray();
        var files = all.Where(file => !IsExcluded(file)).ToArray();
        var excluded = all.Where(IsExcluded).ToArray();
        var shown = files.Where(file => choices.Files switch
        {
            FileFilter.New => file.State == CourseMaterialState.New,
            FileFilter.Mine => file.State is CourseMaterialState.Modified or CourseMaterialState.Personal,
            _ => true,
        }).ToArray();
        var found = shown;
        string prefix = choices.ShownLayout != CourseFileLayout.List && choices.FileFolder.Length > 0 ? choices.FileFolder + "/" : "";
        if (prefix.Length > 0)
        {
            var inside = shown.Where(file => file.Path.StartsWith(prefix, StringComparison.Ordinal)).ToArray();
            if (inside.Length > 0) shown = inside;
            else
            {
                choices = choices with { FileFolder = "" };
                prefix = "";
            }
        }
        var rows = new Values<CourseFileRow>(Rows(shown, choices, edits.Renaming, prefix));
        // An engine that has not read the folder has no files: nothing to count.
        bool unread = all.Length == 0 && !model.Materials.IsLoaded, loading = unread && (model.Materials.IsLoading || edits.IsListing && (model.Materials.Problem is null || model.Materials.Problem == edits.Old));
        string? link = excluded.Length switch { 0 => null, 1 => text["1_excluded_46086b"], _ => text.Format("excluded_ef977a", excluded.Length) };
        string count = text.Plural("file_de516f_one", "file_de516f_other", files.Length);
        return new CoursePage(choices, Cover(model, source, signedOut),
            archive.IsEnabled || model.Lessons.Length > 0, LessonCount(model.Counts),
            model.Lessons.Length == 0 && reading, new(lessons), lessons.Count > 0 ? null : NoLessons(model, reading), signedOut,
            unread ? "" : count, loading, rows,
            loading || shown.Length > 0 ? null : unread ? text["CourseFilesUnread"] : text[choices.Files switch
            {
                FileFilter.New => "no_new_files_94188f",
                FileFilter.Mine => "no_personal_files_or_files_edited_by_you_a66a0b",
                _ => "no_materials_in_this_course_e66a9b",
            }], unread && !loading,
            unread ? "" : EngineText.Join(count, source.Tray?.LastSyncAt is { } at ? text.IsToday(at) ? text.Format("synced_at_e1b3f4", text.Clock(at)) : text.Format("CourseSynced", text.When(at)) : null, link), link,
            new(choices.Excluded ? Sorted(excluded, choices).Select(file => File(file, 0)) : []), Problem(model.Materials.Problem, edits))
        {
            Columns = choices.ShownLayout == CourseFileLayout.Columns ? Columns(found, choices, edits.Renaming, rows) : new([]),
            CanEdit = model.Materials is { IsLoaded: true, IsBusy: false },
            ExcludedUpdates = new(model.Materials.ExcludedUpdates.Select(update => text.Format("excluded_was_updated_on_df5363", update.Name, EngineText.Platform(source.Settings?.MoodleSite)))),
            LessonsNotice = model.Lessons.Length == 0 ? null : signedOut || signingIn ? text["sign_in_with_polimi_to_play_and_refresh_lessons_f5028c"]
                : !archive.HasArchive && archive.IsEnabled ? text["the_course_s_name_on_webeep_doesn_t_carry_its_co_5efa54"] : null,
            LessonsProblem = lessonsProblem ?? archive.Problem,
            IsSigningIn = signingIn, CanAddLesson = archive.CanAddLessons, OldestFirst = oldest,
            Toast = edits.Last is not { } done ? null : new(done.Text, done.FileId is null ? CourseToastAction.Undo
                : excluded.Any(file => file.Id == done.FileId) ? CourseToastAction.DownloadAgain : CourseToastAction.None /* or the listing is not read yet */, done.FileId is not null), // a binned file is offered as a download, not as an Undo
        };
    }

    private string? Problem(CourseMaterialsStatusProblem? problem, CourseEdits edits) => edits.Refused != Status.Ok ? Refusal(text, edits.Refused)
        : problem is { Kind: CourseMaterialsStatusProblemKind.Failed } && problem != edits.Hidden && problem != edits.Old ? problem.Text : null;

    /// <summary>Why the engine did not take a command on a file.</summary>
    internal static string Refusal(EngineText text, int status) => status switch
    {
        Status.NotFound => text["it_s_no_longer_where_beepbar_put_it_you_may_have_228011"],
        Status.NotSignedIn => text["ShellSignIn"],
        Status.State => text["choose_the_materials_folder_in_settings_91e53a"],
        _ => text["course_could_not_be_read_6c104a"],
    };

    /// <summary>Where a file can go, as on the Mac: the folder of the course and every other one with files in it.</summary>
    public IReadOnlyList<(string Path, string Name)> Folders(CourseModel model, string from) => Folders(text, model, from);

    internal static IReadOnlyList<(string Path, string Name)> Folders(EngineText text, CourseModel model, string from) =>
        [.. new[] { "" }.Concat(model.Files.Where(file => !IsExcluded(file) && !CourseFiles.IsClutter(file.Path)).Select(file => CourseFiles.Folder(file.Path)))
            .Distinct().Where(folder => folder != from).Select(folder => (folder, folder.Length == 0 ? text["course_folder_b6afcc"] : folder))];

    internal static bool IsExcluded(CourseMaterial file) => file.State is CourseMaterialState.Excluded or CourseMaterialState.Trashed;

    // ----- The cover -----

    private CourseCover Cover(CourseModel model, CoursePage.Source source, bool signedOut)
    {
        var (course, counts) = (model.Course, model.Counts);
        var meta = new List<string>();
        if (counts is { CountsKnown: true, ToWatch: { } left, Done: { } done })
        {
            meta.Add(left > 0 ? text.Format("to_watch_h_99a75e", left, counts.HoursLeft) : text["all_done_d146c4"]);
            meta.Add(text.Format("of_done_61f02f", done, counts.Total));
        }
        if (source.Settings?.RootPath is { Length: > 0 } root && course.Folder.Length > 0) meta.Add(Short(Path.Combine(root, course.Folder), home));
        CourseLesson? Named(string? id) => id is null ? null : model.Lessons.FirstOrDefault(lesson => lesson.Id == id);
        string? play = Named(model.TargetLessonId) is not { } target || model.Recordings.Access is CourseRecordingsAccess.SigningIn or CourseRecordingsAccess.Off ? null
            : signedOut ? text["sign_in_with_polimi_to_play_9c3e49"]
            : (target.Fraction > 0, target.Number) switch
            {
                (true, { } number) => text.Format("resume_lesson_aaf63c", number),
                (false, { } number) => text.Format("start_lesson_9c7339", number),
                (true, null) => text.Format("resume_e7115f", target.Title),
                (false, null) => text.Format("start_ee3066", target.Title),
            };
        return new CourseCover(course.Title, course.HueIndex, counts.Status, counts.Status is { } status ? text[Key(status)] : null, new(meta), play,
            Named(model.MarkTargetLessonId) is { } latest ? text.Format("attended_in_class_mark_as_done_58c3d9", latest.Title) : null, course.ShortName);
    }

    private static string Key(CourseCountsStatus status) => PanelModelBuilder.Key(Enum.Parse<HomeCardsItemStatus>(status.ToString()));

    /// <summary>«Documents\Polimi\NAML»: inside the user's own folder its path says nothing.</summary>
    internal static string Short(string path, string home) => path.StartsWith(home + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase) ? path[(home.Length + 1)..] : path;

    // ----- Lessons -----

    private string LessonCount(CourseCounts counts)
    {
        string total = text.Plural("lesson_a80e31_one", "lesson_a80e31_other", counts.Total);
        return counts is { CountsKnown: true, Done: { } done } ? EngineText.Join(total, text.Format("done_235f90", done)) : total;
    }

    /// <summary>By week. What is to do starts from the oldest, so that the next lesson is on top; all of them from the newest.</summary>
    private List<CourseLessonRow> Lessons(CourseModel model, CourseChoices choices, bool oldestFirst)
    {
        // The engine lists them oldest first. Without a checkbox nobody has read whether it is done: it stays.
        var shown = model.Lessons.Where(lesson => choices.Lessons == LessonFilter.All || !(lesson.CheckboxVisible && lesson.IsDone) || choices.Ticked.Contains(lesson.Id));
        if (!oldestFirst) shown = shown.Reverse();
        var rows = new List<CourseLessonRow>();
        foreach (var week in shown.GroupBy(lesson => Monday(text.Local(lesson.Date).Date)))
        {
            int left = week.Count(lesson => lesson.CheckboxVisible && !lesson.IsDone);
            rows.Add(new CourseLessonRow(null, text.Format("week_of_7ba7e5", text.ShortDay(week.Key)), "",
                week.Any(lesson => !lesson.CheckboxVisible) ? "" : left > 0 ? text.Format("to_do_f2c732", left) : text["done_f68949"], null, false, false, false));
            rows.AddRange(week.Select(lesson => Lesson(lesson, model.Recordings.Access == CourseRecordingsAccess.Ready)));
        }
        return rows;

        static DateTime Monday(DateTime day) => day.AddDays(-(((int)day.DayOfWeek + 6) % 7));
    }

    private CourseLessonRow Lesson(CourseLesson lesson, bool canPlay)
    {
        string name = lesson.Title.Trim(), day = text.Weekday(lesson.Date);
        bool started = lesson is { CheckboxVisible: true, IsDone: false, Fraction: > 0 };
        if (lesson is { IsNew: true, IsDone: false }) day = text["new_75c1bb"] + day;
        return new CourseLessonRow(lesson.Id,
            lesson.Number is not { } number ? name : name.Length == 0 || name == lesson.Kind ? text.Format("lesson_d0a814", number) : $"{number} · {name}",
            EngineText.Join(day, Kind(lesson.Kind.Trim())),
            lesson.Minutes is not { } minutes ? "" : started ? text.Left(minutes, lesson.Fraction) : PanelModelBuilder.Duration(minutes),
            started ? lesson.Fraction : null, lesson is { CheckboxVisible: true, IsDone: true }, lesson.CheckboxVisible, lesson.InWatchlist)
        {
            CanCheck = lesson.CheckboxEnabled, CanPlay = canPlay, IsAdded = lesson.IsAdded,
        };
    }

    /// <summary>The archive writes the kind in its own words, and the engine passes it on as it is (RecmanPresentation.kindNames).</summary>
    private string? Kind(string kind) => kind.ToLowerInvariant() switch
    {
        "" or "lezione" or "lecture" => null,
        "laboratorio" or "lab" or "laboratory" => text["CourseKindLab"],
        "esercitazione" or "esercitazioni" or "exercise" or "exercises" or "tutorial" => text["CourseKindExercise"],
        _ => kind,
    };

    private CourseEmpty? NoLessons(CourseModel model, bool reading) =>
        model.Lessons.Length > 0 ? new(text["nothing_to_watch_f300ec"], text["every_lesson_is_marked_as_done_find_them_under_a_c4a7e8"])
        : !model.Recordings.HasArchive ? new(model.Course.DisplayName, text["the_course_s_name_on_webeep_doesn_t_carry_its_co_afada9"])
        : reading ? null
        : model.Recordings.IsListed ? new(text["no_recordings_yet_448e07"], text["when_one_is_published_you_ll_find_it_here_a2bd28"])
        : model.Recordings.Access != CourseRecordingsAccess.Ready ? new(text["sign_in_with_polimi_to_see_the_lessons_f61419"], text["beepbar_doesn_t_have_this_course_s_list_yet_f69593"])
        : new(text["list_unavailable_b9fcfd"], null);

    // ----- Files -----

    /// <summary>The folders as the engine lists them, each with its files in the chosen order. With a filter every folder is open.</summary>
    private IEnumerable<CourseFileRow> Rows(CourseMaterial[] files, CourseChoices choices, string? renaming, string folder = "", int depth = 0)
    {
        foreach (var inside in files.Where(file => file.Path.IndexOf('/', folder.Length) > folder.Length).GroupBy(file => file.Path[folder.Length..file.Path.IndexOf('/', folder.Length)]))
        {
            string path = folder + inside.Key;
            bool open = choices.ShownLayout == CourseFileLayout.List && (choices.Files != FileFilter.All || !choices.Folded.Contains(path));
            yield return new CourseFileRow(null, path, inside.Key, depth, open, "", CourseMaterialState.Synced, text.Plural("file_de516f_one", "file_de516f_other", inside.Count()), "", "");
            if (!open) continue;
            foreach (var row in Rows([.. inside], choices, renaming, path + "/", depth + 1)) yield return row;
        }
        foreach (var file in Sorted(files.Where(file => file.Path.IndexOf('/', folder.Length) <= folder.Length), choices)) yield return File(file, depth) with { IsRenaming = file.Id == renaming };
    }

    private Values<CourseColumn> Columns(CourseMaterial[] files, CourseChoices choices, string? renaming, Values<CourseFileRow> last)
    {
        var columns = new List<CourseColumn>();
        string folder = "";
        while (folder != choices.FileFolder)
        {
            string next = CourseFiles.Child(choices.FileFolder, folder), prefix = folder.Length == 0 ? "" : folder + "/";
            var inside = prefix.Length == 0 ? files : [.. files.Where(file => file.Path.StartsWith(prefix, StringComparison.Ordinal))];
            columns.Add(new(folder, new(Rows(inside, choices, renaming, prefix).Select(row => row.Id is null && row.Path == next ? row with { IsOpen = true } : row))));
            folder = next;
        }
        columns.Add(new(folder, last));
        return new(columns);
    }

    /// <summary>«Lab 2» comes before «Lab 10».</summary>
    private static readonly IComparer<string> Names = CultureInfo.CurrentCulture.CompareInfo.GetStringComparer(CompareOptions.NumericOrdering | CompareOptions.IgnoreCase);

    private static IOrderedEnumerable<CourseMaterial> Sorted(IEnumerable<CourseMaterial> files, CourseChoices choices)
    {
        var (sort, down) = (choices.Sort, choices.Descending);
        var sorted = sort switch
        {
            FileSort.Date => down ? files.OrderByDescending(file => file.Modified) : files.OrderBy(file => file.Modified),
            FileSort.Size => down ? files.OrderByDescending(file => file.Bytes) : files.OrderBy(file => file.Bytes),
            _ => down ? files.OrderByDescending(file => file.Name, Names) : files.OrderBy(file => file.Name, Names),
        };
        return sorted.ThenBy(file => file.Id, StringComparer.Ordinal);
    }

    private CourseFileRow File(CourseMaterial file, int depth) => File(text, file, depth);

    internal static CourseFileRow File(EngineText text, CourseMaterial file, int depth) => new(file.Id, file.Path, file.Name, depth, false,
        file.State switch
        {
            CourseMaterialState.New => text["new_373317"],
            CourseMaterialState.Modified => text["edited_by_you_228724"],
            CourseMaterialState.Personal => text["yours_9690dd"],
            _ => IsExcluded(file) && file.IsLocallyModified ? text["your_edits_are_in_the_trash_1574b1"] : "",
        }, file.State,
        // The engine has no size for a file that is gone, and the time is when it was excluded. A time that the disk does not tell is year 1.
        IsExcluded(file) ? "" : file.Modified.Year == 1 ? "—" : text.File(file.Modified), IsExcluded(file) ? "" : text.Size(file.Bytes), file.UpdatedOnMoodle ? text["updated_on_webeep_c5704a"] : "")
    {
        IconKey = file.IconKey, Version = (file.Modified, file.Bytes),
        Detail = IsExcluded(file) ? text["excluded_returns_at_the_next_sync_with_download_83b8ac"] : "",
    };
}
