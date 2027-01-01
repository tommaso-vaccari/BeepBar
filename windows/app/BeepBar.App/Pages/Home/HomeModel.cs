using System.Collections;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>A list that is equal to another with the same items, so that a page that did not change is not drawn again.</summary>
internal sealed class Values<T>(IEnumerable<T> items) : IReadOnlyList<T>, IEquatable<Values<T>>
{
    private readonly T[] _items = [.. items];
    public T this[int index] => _items[index];
    public int Count => _items.Length;
    public IEnumerator<T> GetEnumerator() => ((IEnumerable<T>)_items).GetEnumerator();
    IEnumerator IEnumerable.GetEnumerator() => _items.GetEnumerator();
    public bool Equals(Values<T>? other) => other is not null && _items.AsSpan().SequenceEqual(other._items);
    public override bool Equals(object? other) => Equals(other as Values<T>);
    public override int GetHashCode() => _items.Length;
}

/// <summary>The lesson a course goes on with.</summary>
/// <param name="Title">«L15 · Gradient descent», or the sign-in that playing needs.</param>
/// <param name="Amount">«62%», or how long it is when nobody started it.</param>
internal sealed record HomeNext(string Verb, string Title, string Amount, bool NeedsSignIn, string Label, string LessonId);

/// <param name="ToWatch">«10 da guardare», empty for a finished course: its status says it.</param>
/// <param name="New">«1 nuova», empty without new lessons.</param>
/// <param name="Files">«3 file», empty without new files.</param>
/// <param name="StatusText">Null for a course without lessons, or whose list is not here.</param>
/// <param name="PendingNote">The numbers are the saved ones: why.</param>
/// <param name="Summary">What stands in for the lesson to play when there is none.</param>
/// <param name="MarkTarget">The lesson that «In aula» marks, null for none.</param>
internal sealed record HomeCard(long Id, string ShortName, string Title, string Name, long Hue, string Meta, string ToWatch, string New, string Files, long Unseen,
    HomeCardsItemStatus Status, string? StatusText, long Done, long Total, string ProgressLabel, Values<(double Watched, bool IsNew)> Histogram,
    string? PendingNote, string? LastFile, HomeNext? Next, string? MarkTarget, string MarkLabel, string? Summary, bool IsDone)
{
    /// <summary>«~15 h · Non aggiornato», empty when nothing is left.</summary>
    public string Left { get; init; } = "";
}

internal sealed record HomeLessonRow(string Id, long CourseId, string Course, string CourseName, long Hue, string Title, string Detail, string Amount, double? Progress, bool HasCheckbox, bool CanCheck)
{
    /// <summary>Which way the Watchlist item of the menu goes.</summary>
    public bool InWatchlist { get; init; }
}

/// <param name="Place">«NAML · Slide».</param>
/// <param name="Path">Inside the folder of the course.</param>
internal sealed record HomeFileRow(string Id, long CourseId, string Name, string Extension, string Place, long Hue, bool IsNew, string Time, string Path);

/// <param name="Action">The button, null when BeepBar goes on by itself.</param>
internal sealed record HomeNotice(string Title, string Detail, string? Action, PanelCommand Command = default)
{
    /// <summary>News rather than a problem: the user can close it.</summary>
    public bool IsNews { get; init; }
}

/// <summary>The one notice about AI agents, for who saw the tour before it had their step (#985). Same rule as on the Mac.</summary>
internal static class AgentsNotice
{
    /// <param name="agentsAllowed">Null while the engine does not say.</param>
    public static bool Shows(bool tourSeen, bool? agentsAllowed, bool tourThisLaunch, bool handled) => tourSeen && agentsAllowed == false && !tourThisLaunch && !handled;
}

/// <summary>What the notice needs from the app.</summary>
/// <param name="TourThisLaunch">The tour is open, or was since BeepBar started.</param>
/// <param name="Handle">For good: the notice never comes back.</param>
internal sealed record AgentsNoticeHost(Func<bool> TourSeen, Func<bool> TourThisLaunch, Func<bool> IsHandled, Action Handle);

/// <summary>What has just been done to a lesson or to a file, or why it was not.</summary>
internal sealed record HomeToast(string Text, bool CanUndo)
{
    /// <summary>The file went to the Recycle Bin: what takes it back is a download.</summary>
    public bool IsTrash { get; init; }
}

/// <summary>What the menu of a file offers.</summary>
/// <param name="Preview">The file as its course has it, null when the engine has not read it.</param>
/// <param name="Folders">Where it can go: the path inside the course, and the name.</param>
internal sealed record HomeFileMenu(bool CanEdit, CourseFileRow? Preview, IReadOnlyList<(string Path, string Name)> Folders)
{
    /// <summary>False while the engine reads the files of the course: whether this one is there is not known.</summary>
    public bool IsRead { get; init; } = true;
}

/// <summary>Home in one language: the Mac's HomeScreen on the engine's read models.</summary>
internal sealed record HomePage(string CoursesNote, Values<HomeNotice> Notices, Values<HomeCard> Cards, string? CoursesEmpty,
    bool ShowsLessons, Values<HomeLessonRow> Lessons, string? LessonsEmpty, string? MoreLessons,
    string FilesTitle, string FilesNote, bool HasNewFiles, string? ToResolve, Values<HomeFileRow> Files, Values<HomeFileRow> OtherFiles, string? FilesEmpty)
{
    public HomeToast? Toast { get; init; }
    /// <summary>The file whose name is a field. The text is in the session: here it would draw the page again at every letter.</summary>
    public (long Course, string File)? Renaming { get; init; }

    /// <summary>How the courses are drawn. Only the plan of this layout is there.</summary>
    public HomeLayout Layout { get; init; }
    public string CoursesTitle { get; init; } = "";
    public string LessonsTitle { get; init; } = "";
    public string LessonsNote { get; init; } = "";
    public HomeGo? Go { get; init; }
    public HomeWeekPlan? Week { get; init; }
    public HomeMosaicPlan? Mosaic { get; init; }
    public HomeSemesterPlan? Semester { get; init; }

    /// <summary>The pane of the courses would look the same.</summary>
    // The week shows no card.
    public bool HasCoursesOf(HomePage other) => Layout == other.Layout && (Week is not null || Cards.Equals(other.Cards))
        && CoursesEmpty == other.CoursesEmpty && ShowsLessons == other.ShowsLessons
        && Go == other.Go && Week == other.Week && Mosaic == other.Mosaic && Semester == other.Semester;

    /// <summary>The read models the page draws from.</summary>
    internal sealed record Source(HomeModel? Home, TrayModel? Tray, CoursesModel? Courses, SettingsModel? Settings, AccountModel? Account);
}

internal sealed class HomeBuilder(EngineText text)
{
    /// <summary>As many rows as the engine sends.</summary>
    private const int MostLessons = 8;

    /// <summary>Why the numbers of a course are the saved ones, null when they are not.</summary>
    public static string? Pending(EngineText text, HomeCardsItem card) =>
        !card.IsPending ? null : text[card.LessonsState == HomeCardsItemLessonsState.Failed ? "not_up_to_date_40ccd6" : "loading_3ca791"];

    /// <param name="lesson">Its number is enough where the title is not at hand.</param>
    public HomeToast Marked(HomeLesson lesson) => new(lesson.Number is { } number ? text.Format("lesson_marked_as_done_1fa75f", number) : text.Format("marked_as_done_8a867c", lesson.Title), true);
    public HomeToast Marked(HomeLessonRow lesson) => new(text.Format("marked_as_done_8a867c", lesson.Title), true);
    /// <summary>The Mac's words when an «Annulla» is refused; it stays on offer.</summary>
    public HomeToast NotUndone => new(text["couldn_t_undo_the_lesson_stays_marked_as_done_e4d7b8"], true);
    public HomeToast Refused => new(text["couldn_t_save_the_lesson_status_try_again_f8727e"], false);
    public HomeToast WatchlistRefused => new(text["couldn_t_save_the_watchlist_try_again_3740d8"], false);

    /// <summary>Why the engine did not take a command on a file.</summary>
    public HomeToast FileRefused(int status) => new(CourseBuilder.Refusal(text, status), false);
    public CourseFileRow Row(CourseMaterial file) => CourseBuilder.File(text, file, 0);
    public IReadOnlyList<(string Path, string Name)> Folders(CourseModel course, CourseMaterial file) => CourseBuilder.Folders(text, course, CourseFiles.Folder(file.Path));

    public HomePage Build(HomePage.Source source, HomeLayout layout, bool offersAgents = false)
    {
        var (home, tray, courses, settings, account) = source;
        var cards = home?.Cards ?? [];
        var names = cards.ToDictionary(card => card.CourseId);
        bool showsLessons = ShowsLessons(home, tray, settings);
        long total = home?.NewFilesTotal ?? 0, waiting = home?.ToResolve ?? 0;
        var files = (home?.FileRows ?? []).Select(row => File(row.CourseId, row.File, names)).ToArray();
        var lessons = home?.LessonRows ?? [];
        long more = home?.MoreLessons ?? 0;

        HomePlans? plans = layout == HomeLayout.Column || cards.Length == 0 ? null
            : new(text, Array.ConvertAll(cards, card => new HomeCourse(card, text, PanelModelBuilder.NeedsSignIn(card, tray))), showsLessons);
        var go = plans?.Go();
        var featured = new HashSet<string>();
        var week = layout == HomeLayout.Week ? plans?.Week(featured) : null;
        var mosaic = layout == HomeLayout.Mosaic ? plans?.Mosaic(go!) : null;
        var semester = layout == HomeLayout.Semester ? plans?.Semester() : null;
        if (featured.Count > 0)
        {
            // The engine's list has only the first rows: without some of them it needs those that follow.
            HomeLesson[] left = [.. cards.SelectMany(card => card.Lessons).Where(lesson => !lesson.IsDone && !featured.Contains(lesson.Id))
                .OrderByDescending(lesson => lesson.Date).ThenByDescending(lesson => lesson.Number ?? 0).ThenByDescending(lesson => lesson.Id, StringComparer.Ordinal)];
            lessons = left[..Math.Min(left.Length, MostLessons)];
            more = left.Length - lessons.Length;
        }

        return new HomePage(
            home is null || cards.Length == 0 ? "" : week?.Current.Range ?? mosaic?.Note ?? semester?.Note ?? text.Format("to_watch_h_99a75e", home.ToWatchTotal, home.HoursTotal),
            new(Notices(tray, courses, settings, account, layout, offersAgents)),
            new(cards.Select(card => Card(card, tray))),
            home is null || cards.Length > 0 ? null
                : text[account?.State == AccountState.Connected ? "no_synced_courses_choose_which_to_sync_from_not_64be14" : "sign_in_to_webeep_to_see_your_courses_02c456"],
            showsLessons,
            new(lessons.Select(lesson => Lesson(lesson, names))),
            home is null || lessons.Length > 0 ? null
                : text[cards.Any(card => card.LessonsState == HomeCardsItemLessonsState.Failed) ? "lessons_are_not_up_to_date_bbef31"
                    : cards.Any(card => card.LessonsState == HomeCardsItemLessonsState.Loading) ? "loading_lessons_cf8efb"
                    : featured.Count > 0 ? "the_rest_is_already_in_the_week_on_the_left_7ed350" : "nothing_left_to_watch_e6b1f8"],
            more > 0 ? text.Format("more_in_your_courses_7f5f4f", more) : null,
            text[total == 0 ? "recent_materials_bb604d" : "new_materials_84e6b0"],
            total > 0 ? text.Format("since_yesterday_03aa0e", total)
                : tray?.LastSyncAt is { } at ? text.Format("nothing_new_since_5b0191", text.Time(at)) : text["nothing_new_bdfb9e"],
            total > 0,
            waiting == 0 ? null : text.Plural("file_to_resolve_3f1d61_one", "file_to_resolve_3f1d61_other", waiting),
            new(files), new((home?.OtherFileRows ?? []).Select(row => File(row.CourseId, row.File, names))),
            home is null || files.Length > 0 || waiting > 0 ? null : text[total == 0 ? "no_materials_available_ba7a02" : "no_new_files_since_the_last_sync_d68644"])
        {
            Layout = layout, Go = go, Week = week, Mosaic = mosaic, Semester = semester,
            CoursesTitle = text[layout switch
            {
                HomeLayout.Week => "this_week_7f2590", HomeLayout.Mosaic => "backlog_86f205", HomeLayout.Semester => "the_semester_39ce9f", _ => "your_courses_29b1b1",
            }],
            LessonsTitle = text[layout == HomeLayout.Week ? "to_catch_up_e3b64f" : "to_watch_771669"],
            LessonsNote = text[layout == HomeLayout.Week ? "before_last_week_80fc76" : "newest_first_f13590"],
        };
    }

    /// <summary>
    /// The Mac shows the list when recordings are on, which no read model says. The state of the tray says it only when
    /// nothing else is going on: in the others, courses with lessons do.
    /// </summary>
    public static bool ShowsLessons(HomeModel? home, TrayModel? tray, SettingsModel? settings) =>
        settings?.MoodleSite is null or "polimi" // the only university with recordings
        && tray?.ShellState switch
        {
            TrayShellState.Norec => false,
            null or TrayShellState.Ok or TrayShellState.Caughtup or TrayShellState.Polimi => true,
            _ => home is null || home.LessonRows.Length > 0 || home.Cards.Any(card => card.HasLessons || card.IsPending),
        };

    private HomeCard Card(HomeCardsItem card, TrayModel? tray)
    {
        var next = card.NextLessonId is { } id ? card.Lessons.FirstOrDefault(lesson => lesson.Id == id) : null;
        bool pending = card.IsPending, lessons = card.HasLessons;
        string? note = Pending(text, card);
        string files = text.Files(card.NewFiles);
        string meta = !lessons ? note ?? (card.NewFiles == 0 ? text["nothing_new_e2ba72"] : files)
            : card.ToWatch == 0 ? text.Format("lessons_all_done_6f1569", card.Total)
            : text.Format("to_watch_h_99a75e", card.ToWatch, card.HoursLeft);
        bool done = lessons && card.ToWatch == 0;
        // The saved numbers are enough to say that a course is finished, not to play or mark a lesson.
        string? summary = done ? text.Format("all_lessons_done_34da31", card.Total)
            : pending || lessons ? null : card.NewFiles == 0 ? text["nothing_new_904484"] : files;
        long finished = card.Total - card.ToWatch;
        return new HomeCard(card.CourseId, card.ShortName, PanelModelBuilder.Title(card), card.Name, card.HueIndex, meta,
            !lessons ? meta : done ? "" : text.Format("to_watch_bb659b", card.ToWatch),
            card.NewLessons == 0 ? "" : text.Plural("new_68e262_one", "new_68e262_other", card.NewLessons),
            card.NewFiles == 0 ? "" : text.Plural("file_de516f_one", "file_de516f_other", card.NewFiles), card.NewLessons + card.NewFiles,
            card.Status, pending || !lessons ? null : text[PanelModelBuilder.Key(card.Status)], finished, card.Total,
            lessons ? text.Format("of_lessons_done_722a58", finished, card.Total) : "",
            new(pending ? [] : HomeLayoutMath.Bars(card.Histogram)),
            lessons ? note : null,
            pending || lessons || card.LastFileName is null ? null : text.Format("latest_45a200", card.LastFileName),
            next is null || pending ? null : Play(card, next, tray),
            pending || card.ToWatch == 0 ? null : card.MarkTargetLessonId, text["attended_in_class_mark_the_latest_lesson_as_done_a9823b"],
            summary, done) { Left = EngineText.Join(lessons && card.ToWatch > 0 ? $"~{card.HoursLeft} h" : null, note) };
    }

    private HomeNext Play(HomeCardsItem card, HomeLesson next, TrayModel? tray)
    {
        string verb = Verb(next);
        if (PanelModelBuilder.NeedsSignIn(card, tray))
        {
            string signIn = text["sign_in_with_polimi_to_play_9c3e49"];
            return new HomeNext(verb, signIn, "", true, EngineText.Join(signIn, next.Title), next.Id);
        }
        int percent = PanelModelBuilder.Percent(next.Progress);
        return new HomeNext(verb, PanelModelBuilder.Title(next.Number, next.Title), percent > 0 ? $"{percent}%" : Length(next.Minutes), false, $"{verb} {next.Title}", next.Id);
    }

    private string Verb(HomeLesson lesson) => text[lesson.Fraction > 0 ? "resume_2f25ef" : "start_3abbe1"];
    private static string Length(long? minutes) => minutes is { } known ? PanelModelBuilder.Duration(known) : "";

    private HomeLessonRow Lesson(HomeLesson lesson, Dictionary<long, HomeCardsItem> names)
    {
        var card = names.GetValueOrDefault(lesson.CourseId);
        string name = lesson.Title.Trim();
        bool started = lesson.Fraction > 0 && !lesson.IsDone;
        return new HomeLessonRow(lesson.Id, lesson.CourseId, card?.ShortName ?? "", card?.Name ?? "", card?.HueIndex ?? 0,
            lesson.Number is not { } number ? name : name.Length == 0 ? text.Format("lesson_d0a814", number) : text.Format("lesson_fcf7e8", number, name),
            (lesson.IsNew ? text["new_75c1bb"] : "") + text.Weekday(lesson.Date),
            lesson.Minutes is { } minutes ? started ? text.Left(minutes, lesson.Fraction) : Length(minutes) : "",
            started ? lesson.Fraction : null, lesson.CheckboxVisible, lesson.CheckboxEnabled) { InWatchlist = lesson.InWatchlist };
    }

    private HomeFileRow File(long course, HomeMaterial file, Dictionary<long, HomeCardsItem> names)
    {
        var card = names.GetValueOrDefault(course);
        return new HomeFileRow(file.Id, course, file.Name, file.Extension, EngineText.Join(card?.ShortName, file.Folder), card?.HueIndex ?? 0,
            file.State == HomeMaterialState.New, text.Recent(file.Modified), file.Path);
    }

    /// <summary>What keeps the page from being true. Files that wait for a choice have their own line, among the files.</summary>
    private IEnumerable<HomeNotice> Notices(TrayModel? tray, CoursesModel? courses, SettingsModel? settings, AccountModel? account, HomeLayout layout, bool offersAgents)
    {
        // The retry, the sign-in's answer and the saved list are the rows of the Mac's HomeScreen (#933).
        if (courses?.LoadError is { Length: > 0 } error) yield return new(text["course_list_not_refreshed_8ccf88"], error, text["retry_98ac87"], PanelCommand.RefreshCourses);
        switch (tray?.ShellState)
        {
            case TrayShellState.Webeep: yield return new(text["sign_in_again_3f7896"], text["materials_are_on_hold_90ceda"], text["sign_in_30c4f4"], PanelCommand.SignInWeBeep); break;
            case TrayShellState.Polimi: yield return new(text["polimi_sign_in_expired_4d909a"], text["your_lessons_stay_here_aa1b3b"], text["sign_in_30c4f4"], PanelCommand.SignInPolimi); break;
            case TrayShellState.Nofolder:
                yield return new(text.Format("can_t_find_c34382", PanelModelBuilder.FolderName(settings?.RootPath) ?? text["the_courses_folder_22fee8"]), text["TrayFolderMoved"], text["choose_21091c"], PanelCommand.ChooseFolder);
                break;
        }
        if (offersAgents) yield return new(text["new_an_ai_assistant_can_help_you_with_your_cours_65f8af"], "", text["see_how_d0b716"], PanelCommand.OpenAgents) { IsNews = true };
        if (layout != HomeLayout.Column) yield break; // the Mac has these two only among its cards (#933)
        if (account?.Feedback is { Length: > 0 } feedback) yield return new(text["sign_in_322a22"], feedback, text["account_ea4b7f"], PanelCommand.OpenAccount);
        // Not while it loads, unlike the Mac: at every launch the saved list is there first, and the notice would flash (#933).
        if (courses is { Freshness: CoursesFreshness.Saved, SavedAt: { } saved, IsLoading: false, Courses.Length: > 0 })
            yield return new(text["saved_course_list_6bb2e6"], text.When(saved), text["refresh_60bb46"], PanelCommand.RefreshCourses);
    }
}
