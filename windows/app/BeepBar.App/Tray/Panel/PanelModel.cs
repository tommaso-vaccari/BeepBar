using System.Globalization;
using System.Text.RegularExpressions;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>What a click in the panel asks for. The host performs it.</summary>
internal enum PanelCommand
{
    Sync, Stop, OpenApp, OpenFolder, OpenSettings, Quit,
    Resolve, SignInWeBeep, SignInPolimi, ChooseFolder, AnswerFolder,
    OpenNews, OpenCourse, OpenCourseFiles, Play, MarkDone, Undo,
}

internal sealed record PanelAction(PanelCommand Command, long CourseId = 0, string? LessonId = null);

internal enum PanelTone { None, Ok, Syncing, Warning, Paused }
internal enum PanelButton { Sync, Stop }

internal sealed record PanelHeader(PanelTone Tone, string Title, string Subtitle, PanelButton Button, bool ButtonEnabled);
internal sealed record PanelBanner(string Title, string Subtitle, string Button, PanelAction Action);

/// <summary>A button with its Narrator name.</summary>
internal sealed record PanelLink(string Text, string Label, PanelAction Action);

internal abstract record PanelHero;
/// <summary>The lesson to resume. <see cref="Fraction"/> is null when playing needs the Polimi sign-in first.</summary>
internal sealed record PanelLesson(long CourseId, long Hue, string Course, string Eyebrow, string Title, string Subtitle, double? Fraction,
    PanelLink Play, PanelLink? Mark, string OpenLabel) : PanelHero;
internal sealed record PanelSummary(bool HasFiles, string Title, string Subtitle) : PanelHero;

/// <summary>One course: a row of the list or a tile of the grid.</summary>
internal sealed record PanelCourse(long Id, string ShortName, string Title, long Hue, string Meta, string? New, long Updates,
    HomeCardsItemStatus? Status, string StatusText, long Done, long Total, HomeCardsItemHistogramItem[] Histogram, string ProgressLabel, bool OpensPage)
{
    public bool Equals(PanelCourse? other) =>
        other is not null && Histogram.AsSpan().SequenceEqual(other.Histogram)
        && (Id, ShortName, Title, Hue, Meta, New, Updates) == (other.Id, other.ShortName, other.Title, other.Hue, other.Meta, other.New, other.Updates)
        && (Status, StatusText, Done, Total, ProgressLabel, OpensPage) == (other.Status, other.StatusText, other.Done, other.Total, other.ProgressLabel, other.OpensPage);

    public override int GetHashCode() => Id.GetHashCode();
}

/// <summary>The actions under an open course. <see cref="Note"/> stands in for <see cref="Main"/> when there is nothing to do.</summary>
internal sealed record PanelDetail(string Status, PanelLink? Main, string Amount, bool NeedsSignIn, string? Note, PanelLink? Mark, bool IsUndo, PanelLink? Files, PanelLink Open);

/// <summary>What the panel shows, in one language: the Mac's MenuPanelModel on the engine's read models.</summary>
internal sealed record PanelModel(PanelHeader Header, PanelBanner? Banner, PanelHero? Hero, string CoursesDetail, IReadOnlyList<PanelCourse> Courses, bool CanOpenFolder)
{
    /// <summary>The read models the panel draws from. <see cref="Course"/> is asked only for the lesson to resume and for the open course.</summary>
    internal sealed record Source(TrayModel? Tray, HomeModel? Home, SyncStatusModel? Sync, SettingsModel? Settings, Func<long, CourseModel?> Course, FolderNotice? Folder = null);
}

/// <summary>Builds the panel's values. <paramref name="text"/> looks a key up in Strings/*/Resources.resw.</summary>
internal sealed partial class PanelModelBuilder(Func<string, string> text, CultureInfo culture, TimeProvider time)
{
    private readonly EngineText _texts = new(text, culture, time);

    // The Mac's CourseAbbreviation.connectives.
    private static readonly HashSet<string> Connectives = new(StringComparer.OrdinalIgnoreCase)
    {
        "a", "al", "and", "da", "dei", "del", "della", "delle", "degli", "di", "e", "ed", "for", "in", "of", "on", "per", "the", "to",
        "with", "con", "su", "nel", "nella", "lo", "la", "il", "le", "i", "gli",
    };

    /// <param name="undo">The lesson marked last in this panel, still offered for «Annulla».</param>
    public PanelModel Build(PanelModel.Source source, PanelAction? undo = null)
    {
        var (tray, home, _, settings, _, _) = source;
        var cards = home?.Cards ?? [];
        return new PanelModel(Header(source), Banner(source), Hero(source, undo), CoursesDetail(tray, home),
            [.. cards.Select(card => Course(card, tray, undo))], !string.IsNullOrEmpty(settings?.RootPath));
    }

    /// <summary>The actions of one course, or null when it is not in the panel.</summary>
    public PanelDetail? Detail(PanelModel.Source source, long courseId, PanelAction? undo = null)
    {
        if (source.Home?.Cards.FirstOrDefault(card => card.CourseId == courseId) is not { } card) return null;
        bool caughtUp = source.Tray?.ShellState == TrayShellState.Caughtup;
        long files = caughtUp ? 0 : card.NewFiles;
        var open = new PanelLink(text("open_course_8eb6b9"), Format("open_in_beepbar_8b2b6f", card.ShortName), new(PanelCommand.OpenCourse, courseId));
        var newFiles = files == 0 ? null : new PanelLink(Files(files),
            files == 1 ? text("show_the_new_file_c4fcd7") : Format("show_the_new_files_ceb610", files), new(PanelCommand.OpenCourseFiles, courseId));
        if (!HasLessons(card, source.Tray))
            return new PanelDetail("", newFiles, "", false, newFiles is null ? text("nothing_new_since_the_last_sync_2c94fa") : null, null, false, null, open);

        var course = source.Course(courseId);
        bool isUndo = undo?.CourseId == courseId;
        var mark = isUndo ? UndoLink(undo!)
            : course?.MarkTargetLessonId is { } target
                ? new PanelLink(text("in_class_ebe6a9"), text("attended_in_class_mark_the_latest_lesson_as_done_a9823b"), new(PanelCommand.MarkDone, courseId, target))
                : null;
        string status = Format("of_lessons_done_722a58", card.Total - card.ToWatch, card.Total);
        if (card.ToWatch > 0 && card.HoursLeft > 0) status += Format("left_to_watch_d230f3", $"~{card.HoursLeft} h");
        if (card.ToWatch == 0)
            return new PanelDetail(status, null, "", false, Format("all_lessons_done_34da31", card.Total), mark, isUndo, newFiles, open);
        if (NeedsSignIn(card, source.Tray))
        {
            string signIn = text("sign_in_with_polimi_to_play_9c3e49");
            return new PanelDetail(status, new(signIn, signIn, new(PanelCommand.SignInPolimi)), "", true, null, mark, isUndo, newFiles, open);
        }
        if (course?.Lessons.FirstOrDefault(lesson => lesson.Id == course.TargetLessonId) is not { } next)
            return new PanelDetail(status, new(text("open_lessons_e63b4d"), open.Label, open.Action), "", false, null, mark, isUndo, newFiles, open);
        string title = Title(next);
        int percent = Percent(next);
        string amount = percent > 0 ? $"{percent}%" : next.Minutes is { } minutes ? Duration(minutes) : "";
        return new PanelDetail(status, new(title, Format("play_6a2018", title), new(PanelCommand.Play, courseId, next.Id)), amount, false, null, mark, isUndo, newFiles, open);
    }

    private PanelHeader Header(PanelModel.Source source)
    {
        var (tray, _, sync, _, _, _) = source;
        if (tray is null) return new PanelHeader(PanelTone.None, "BeepBar", "", PanelButton.Sync, false);
        bool stopping = tray.Icon == TrayIcon.Cancelling;
        if (stopping || tray.CanStop || tray.ShellState == TrayShellState.Syncing)
            return new PanelHeader(PanelTone.Syncing, text(stopping ? "cancelling_9f2282" : "syncing_199db9"), Progress(source), PanelButton.Stop, tray.CanStop && !stopping);

        string? last = tray.LastSyncAt is { } at ? Time(at) : null;
        string? done = tray.LastSyncAt is not { } end ? null : _texts.IsToday(end) ? Format("at_bfe69a", last) : _texts.When(end);
        string retry = (sync?.NextAutomaticRun ?? tray.NextAutomaticRun) is { } next ? Format("retrying_at_7a13d5", _texts.Clock(next)) : "";
        var (tone, title, subtitle) = tray.ShellState switch
        {
            TrayShellState.Webeep => (PanelTone.Warning, text("webeep_sign_in_expired_c25ad5"), last is null ? "" : Format("materials_as_of_69782a", last)),
            TrayShellState.Offline => (PanelTone.Paused, text("no_connection_bcca52"), text("retrying_when_the_network_is_back_c4a2cb")),
            TrayShellState.Saver => (PanelTone.Paused, text("paused_data_saver_6018c6"), text("waiting_for_wi_fi_c3216e")),
            TrayShellState.Incomplete => (PanelTone.Warning, text("sync_incomplete_d603f1"),
                (FailedCourse(source) is { } failed ? Format("webeep_isn_t_answering_for_e63abe", failed) : text("some_files_aren_t_up_to_date_1acd58")) + retry),
            TrayShellState.Nofolder => (PanelTone.Warning, text("sync_stopped_e5dc32"), text("the_folder_is_missing_f18c26")),
            TrayShellState.Caughtup => (PanelTone.Ok, text("up_to_date_3ccfe4"), Join(done, text("nothing_new_e1d99a"))),
            _ => (PanelTone.Ok, text("up_to_date_3ccfe4"),
                done is null ? text("not_synced_yet_a749df") : Join(done, tray.NewFilesTotal > 0 ? Files(tray.NewFilesTotal) : null)),
        };
        return new PanelHeader(tone, title, subtitle, PanelButton.Sync, TrayState.CanSync(tray));
    }

    private PanelBanner? Banner(PanelModel.Source source) => source.Tray?.ShellState switch
    {
        _ when source.Folder is { } folder => new(folder.Title, folder.Detail, text("manage_8becc5"), new(PanelCommand.AnswerFolder)), // what the user has not answered yet
        TrayShellState.Pending => new(Plural("file_to_resolve_3f1d61_one", "file_to_resolve_3f1d61_other", Math.Max(1, source.Tray.PendingChoices)), text("choose_what_to_keep_bccf54"),
            text("resolve_ef1029"), new(PanelCommand.Resolve)),
        TrayShellState.Polimi => new(text("polimi_sign_in_expired_4d909a"), text("your_lessons_stay_here_aa1b3b"), text("sign_in_30c4f4"), new(PanelCommand.SignInPolimi)),
        TrayShellState.Webeep => new(text("sign_in_again_3f7896"), text("materials_are_on_hold_90ceda"), text("sign_in_30c4f4"), new(PanelCommand.SignInWeBeep)),
        TrayShellState.Nofolder => new(Format("can_t_find_c34382", FolderName(source.Settings?.RootPath) ?? text("the_courses_folder_22fee8")),
            text("TrayFolderMoved"), text("choose_21091c"), new(PanelCommand.ChooseFolder)),
        _ => null,
    };

    private PanelHero? Hero(PanelModel.Source source, PanelAction? undo)
    {
        var (tray, home, _, _, _, _) = source;
        if (tray is null || home is null) return null;
        var known = home.Cards.Where(card => HasLessons(card, tray)).ToArray();
        if (tray.ShellState != TrayShellState.Caughtup && tray.NextLesson is { } next
            && known.FirstOrDefault(card => card.CourseId == next.CourseId) is { } course)
        {
            var lesson = source.Course(next.CourseId)?.Lessons.FirstOrDefault(item => item.Id == next.LessonId);
            string title = next.Number is { } number ? $"L{number} · {next.Title}" : next.Title;
            int percent = lesson is null ? 0 : Percent(lesson);
            bool signIn = NeedsSignIn(course, tray);
            string subtitle = signIn ? text("sign_in_with_polimi_to_play_9c3e49")
                : percent > 0 ? lesson?.Minutes is { } total
                    ? $"{percent}% · {Format("left_8e5ef6", Duration(Math.Max(1, (long)Math.Round(total * (100 - percent) / 100.0))))}" : $"{percent}%"
                : Join(text("not_started_315f38"), lesson?.Minutes is { } length ? Duration(length) : null);
            var mark = undo?.CourseId == next.CourseId ? UndoLink(undo)
                : !signIn && lesson is { CheckboxVisible: true, CheckboxEnabled: true, IsDone: false }
                    ? new PanelLink(text("done_e41fd4"), Format("mark_as_done_aa72a0", title), new(PanelCommand.MarkDone, next.CourseId, next.LessonId))
                    : null;
            return new PanelLesson(next.CourseId, course.HueIndex, course.ShortName, text(percent > 0 ? "resume_2f25ef" : "next_lesson_e7a25e"), title, subtitle,
                signIn ? null : percent / 100.0,
                signIn ? new(subtitle, subtitle, new(PanelCommand.SignInPolimi)) : new("", Format("play_6a2018", title), new(PanelCommand.Play, next.CourseId, next.LessonId)),
                mark, Format("open_in_beepbar_8b2b6f", course.ShortName));
        }
        if (known.Length == 0)
        {
            if (home.NewFilesTotal == 0) return null;
            int courses = home.Cards.Count(card => card.NewFiles > 0);
            string place = courses == 1 ? text("in_1_course_7f2306") : Format("in_courses_92d5f1", courses);
            return new PanelSummary(true, Files(home.NewFilesTotal), home.FileRows is [var latest, ..] ? place + Format("latest_22e30d", latest.File.Name) : place);
        }
        if (known.Any(card => card.ToWatch > 0)) return null;
        return new PanelSummary(false, text("all_caught_up_9c24b6"), text(tray.ShellState == TrayShellState.Caughtup
            ? "you_ve_watched_every_lesson_nothing_new_94b246" : "you_ve_watched_every_lesson_i_ll_tell_you_when_a_599505"));
    }

    private PanelCourse Course(HomeCardsItem card, TrayModel? tray, PanelAction? undo)
    {
        long files = tray?.ShellState == TrayShellState.Caughtup ? 0 : card.NewFiles;
        if (!HasLessons(card, tray))
        {
            string meta = files > 0 ? Files(files) : text("no_new_files_e445c9");
            return new PanelCourse(card.CourseId, card.ShortName, Title(card), card.HueIndex, meta, null, files, null, "", 0, 0, [], meta, false);
        }
        long done = card.Total - card.ToWatch;
        string? fresh = card.NewLessons > 0 ? Plural("new_68e262_one", "new_68e262_other", card.NewLessons) : null;
        string label = Format("of_lessons_done_722a58", done, card.Total);
        if (card.NewLessons > 0) label += ", " + (card.NewLessons == 1 ? text("1_new_lesson_84e1e4") : Format("new_lessons_cbf225", card.NewLessons));
        // With every lesson done there is nothing to do in place, unless the last mark can still be undone.
        return new PanelCourse(card.CourseId, card.ShortName, Title(card), card.HueIndex,
            card.ToWatch == 0 ? text("all_done_d146c4") : Format("to_watch_bb659b", card.ToWatch), fresh, card.NewLessons + files,
            card.Status, StatusText(card.Status), done, card.Total, card.Histogram, label, card.ToWatch == 0 && undo?.CourseId != card.CourseId);
    }

    private string CoursesDetail(TrayModel? tray, HomeModel? home)
    {
        if (home is null) return "";
        if (!home.Cards.Any(card => HasLessons(card, tray)))
            return home.NewFilesTotal > 0 ? Files(home.NewFilesTotal) : home.Cards.Length > 0 ? text("no_new_files_e445c9") : "";
        if (home.ToWatchTotal == 0) return text("all_done_4396d8");
        return home.HoursTotal > 0 ? Format("to_watch_h_99a75e", home.ToWatchTotal, home.HoursTotal) : Format("to_watch_bb659b", home.ToWatchTotal);
    }

    private string Progress(PanelModel.Source source)
    {
        if (source.Sync?.Progress is not { Total: > 0 } progress) return "";
        string? course = source.Home?.Cards.FirstOrDefault(card => card.CourseId == progress.CurrentCourseId)?.ShortName;
        return Join(Format("TrayFileProgress", progress.Done, progress.Total), course);
    }

    private static string? FailedCourse(PanelModel.Source source)
    {
        long? id = source.Sync?.Summary?.Courses.FirstOrDefault(course => course.Failures > 0)?.CourseId;
        return source.Home?.Cards.FirstOrDefault(card => card.CourseId == id)?.ShortName; // no longer synced: no longer failing
    }

    private static bool HasLessons(HomeCardsItem card, TrayModel? tray) => tray?.ShellState != TrayShellState.Norec && card is { HasLessons: true, Total: > 0 };
    internal static bool NeedsSignIn(HomeCardsItem card, TrayModel? tray) => tray?.ShellState == TrayShellState.Polimi || card.NeedsPlaySignIn;

    private string StatusText(HomeCardsItemStatus status) => text(Key(status));

    internal static string Key(HomeCardsItemStatus status) => status switch
    {
        HomeCardsItemStatus.Behind => "behind_78b327",
        HomeCardsItemStatus.ABitBehind => "a_bit_behind_159a25",
        HomeCardsItemStatus.AlmostCaughtUp => "almost_caught_up_cc5166",
        _ => "caught_up_6d0c8c",
    };

    private PanelLink UndoLink(PanelAction undo) =>
        new(text("undo_524dfc"), text("undo_the_last_lesson_marked_as_done_985595"), undo);

    internal static string Title(CourseLesson lesson) => Title(lesson.Number, lesson.Title);
    internal static string Title(long? number, string title) => number is null ? title : $"L{number} · {title}";

    /// <summary>A name of one or two words says more than its initials («Parallel Computing»); a longer one is shortened («NAML»), as on the Mac.</summary>
    internal static string Title(HomeCardsItem card)
    {
        string name = Extras().Replace(CodePrefix().Replace(card.Name, ""), " ");
        int words = Words().Matches(name).Count(word => !Connectives.Contains(word.Value));
        return words is 0 or > 2 ? card.ShortName : string.Join(' ', name.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
    }

    /// <summary>How much of a lesson that is not finished was watched, 0 when untouched.</summary>
    internal static int Percent(CourseLesson lesson) => Percent(lesson.Progress);
    internal static int Percent(double? progress) => (int)Math.Round((progress ?? 0) * 100) is > 0 and < 100 and var percent ? percent : 0;

    internal static string Duration(long minutes) => minutes >= 60 ? $"{minutes / 60} h {minutes % 60:00}" : $"{minutes} min";

    /// <summary>The last two parts of the path: «Documenti\Polimi».</summary>
    internal static string? FolderName(string? path) =>
        path?.Split(['\\', '/'], StringSplitOptions.RemoveEmptyEntries) is { Length: > 0 } parts ? string.Join('\\', parts.TakeLast(2)) : null;

    private string Time(DateTimeOffset moment) => _texts.Time(moment);
    private string Files(long count) => _texts.Files(count);
    private string Plural(string one, string other, long count) => _texts.Plural(one, other, count);
    private string Format(string key, params object?[] values) => _texts.Format(key, values);
    private static string Join(params string?[] parts) => EngineText.Join(parts);

    [GeneratedRegex(@"^[\d\s]+ - ")] private static partial Regex CodePrefix();
    [GeneratedRegex(@"\[[^\]]*\]|\([^)]*\)")] private static partial Regex Extras();
    [GeneratedRegex(@"[\p{L}\p{N}]+")] private static partial Regex Words();
}
