using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>A line of the Watchlist: a group, when it has no <paramref name="Id"/>, or a lesson.</summary>
/// <param name="Course">The short name of its course, as in the sidebar.</param>
/// <param name="Hue">Null without a course.</param>
/// <param name="Amount">How many lessons a group has; «36 min rimasti» or «1 h 31» of a lesson.</param>
/// <param name="CanLeave">False for a lesson that is only here: taking it off would delete it.</param>
internal sealed record WatchlistRow(string? Id, string Title, string Detail, string Amount, WatchlistWatchlistLessonGroup Group, long CourseId = 0, string Course = "", long? Hue = null,
    double? Progress = null, bool IsDone = false, bool HasCheckbox = false, bool CanCheck = false, bool CanPlay = false, bool CanLeave = false, bool IsLinked = false, bool IsOpen = true);

/// <param name="Notice">Why the lessons cannot be played, with the button to sign in.</param>
/// <param name="Toast">«… segnata come fatta», with the button to undo it.</param>
internal sealed record WatchlistPage(Values<WatchlistRow> Rows, CourseEmpty? Empty, bool CanAdd, bool CanEdit, bool NeedsSignIn, bool IsSigningIn, string? Notice, string? Problem, string? Toast)
{
    internal sealed record Source(WatchlistModel? Watchlist, CoursesModel? Courses);
}

/// <summary>The Mac's WatchlistModel and WatchlistFormat on the engine's read model, which has the groups and the order.</summary>
internal sealed class WatchlistBuilder(EngineText text)
{
    public string this[string key] => text[key];
    public string Done(WatchlistRow row) => text.Format("marked_as_done_8a867c", row.Title);

    public WatchlistPage Build(WatchlistPage.Source source, IReadOnlySet<WatchlistWatchlistLessonGroup> folded, bool oldestFirst, string? problem, string? toast)
    {
        var model = source.Watchlist;
        bool needsSignIn = model?.Access == WatchlistAccess.NeedsSignIn, signingIn = model?.Access == WatchlistAccess.SigningIn;
        var rows = new List<WatchlistRow>();
        foreach (var group in (model?.Lessons ?? []).GroupBy(lesson => lesson.Group).OrderBy(group => group.Key))
        {
            bool open = !folded.Contains(group.Key);
            rows.Add(new WatchlistRow(null, text[group.Key switch
            {
                WatchlistWatchlistLessonGroup.Continuing => "continue_watching_3327f0",
                WatchlistWatchlistLessonGroup.Queued => "up_next_49e0e3",
                _ => "added_from_a_link_b21e2a",
            }], "", group.Count().ToString(System.Globalization.CultureInfo.CurrentCulture), group.Key) { IsOpen = open });
            if (!open) continue;
            // The engine has the newest first, course by course.
            var ordered = oldestFirst ? group.GroupBy(lesson => lesson.CourseId).SelectMany(course => course.OrderBy(lesson => lesson.Lesson.Date)) : group;
            rows.AddRange(ordered.Select(lesson => Row(lesson, source)));
        }
        return new WatchlistPage(new(rows), model is { Lessons.Length: 0 } ? new(text["your_watchlist_is_empty_6df499"], text["choose_a_course_and_bookmark_a_lesson_to_add_it_b15ad1"]) : null,
            model?.CanAddLessons == true, model?.CanEdit == true, needsSignIn, signingIn,
            needsSignIn || signingIn ? text["your_watchlist_is_saved_sign_in_with_polimi_to_p_fbac0f"] : null, problem ?? (needsSignIn ? model!.SignInProblem : null) ?? model?.Problem, toast);
    }

    private WatchlistRow Row(WatchlistWatchlistLesson entry, WatchlistPage.Source source)
    {
        var lesson = entry.Lesson;
        var course = source.Courses?.Courses.FirstOrDefault(course => course.Id == entry.CourseId);
        bool known = lesson.CheckboxVisible, started = lesson is { CheckboxVisible: true, IsDone: false, Fraction: > 0 }, linked = entry.Group == WatchlistWatchlistLessonGroup.Added;
        string name = lesson.Title.Trim(), day = text.Weekday(lesson.Date);
        return new WatchlistRow(lesson.Id,
            lesson.Number is not { } number ? name.Length == 0 ? text["webex_lesson_003fb1"] : name : name.Length == 0 || name == lesson.Kind ? text.Format("lesson_d0a814", number) : text.Format("lesson_fcf7e8", number, name),
            entry.IsUnavailable ? text["no_longer_available_in_the_archive_39e8b3"] : linked ? text["added_from_a_webex_link_80eacb"] + day : lesson is { IsNew: true, IsDone: false } ? text["new_75c1bb"] + day : day,
            lesson.Minutes is not { } minutes ? "" : started ? text.Left(minutes, lesson.Fraction) : PanelModelBuilder.Duration(minutes),
            entry.Group, entry.CourseId ?? 0, course?.ShortName ?? (entry.CourseId is null ? text["webex_link_b0332f"] : entry.CourseName), course?.HueIndex,
            started ? lesson.Fraction : null, known && lesson.IsDone, known, lesson.CheckboxEnabled,
            !entry.IsUnavailable && source.Watchlist!.Access == WatchlistAccess.Ready, entry.CanLeave, linked);
    }
}
