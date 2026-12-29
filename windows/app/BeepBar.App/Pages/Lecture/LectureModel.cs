using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>What the button of the message over the lecture does.</summary>
internal enum LectureAction { None, SignIn, Play, Browser }

/// <param name="Button">Null without a button.</param>
/// <param name="IsBusy">The sign-in is under way.</param>
internal sealed record LectureNotice(string Text, string? Button, LectureAction Action, bool IsBusy = false);

/// <summary>What the student hears a lecture through, and what else there is besides <see cref="AudioKind.Off"/>.</summary>
internal sealed record LectureAudio(AudioKind Choice, Values<AudioKind> Kinds)
{
    /// <summary>Null when this BeepBar cannot enhance it.</summary>
    public static LectureAudio? Of(SettingsModel? settings) => settings?.Recordings.EnhancedAudio is not { } audio ? null
        : new(Enum.Parse<AudioKind>(audio.Choice.ToString()), new([.. audio.Kinds.Select(kind => Enum.Parse<AudioKind>(kind.ToString()))]));

    /// <summary>The key of its name.</summary>
    public static string Key(AudioKind kind) => kind switch { AudioKind.Levelled => "leveled_voice_fa531e", AudioKind.Isolated => "isolated_voice_ae0eaa", _ => "off_afa9b7" };
}

/// <summary>A lesson after the open one.</summary>
/// <param name="Name">«Lezione 16 · Adam and adaptive methods», the long form of the full screen.</param>
internal sealed record LectureRow(string Id, string Title, string Name, string Detail, string Amount, bool IsNew, bool IsDone, bool HasCheckbox, bool CanCheck, long? Number);

/// <summary>The page of a lecture in one language: the Mac's LectureScreen on the engine's read models. Where the player is comes apart, in <see cref="LectureClock"/>.</summary>
/// <param name="Title">«NAML › Lezione 15», over the page.</param>
/// <param name="Name">«Lezione 15 · Gradient descent and momentum».</param>
/// <param name="Meta">The day, how long it is and what is left.</param>
internal sealed record LecturePage(string Title, string Day, string Name, string Course, long Hue, string Meta, bool IsDone, bool CanCheck, bool InWatchlist, bool CanWatch,
    LectureNotice? Notice, Values<LectureRow> Upcoming, string UpcomingNote, string? Problem)
{
    public LectureRow? Next => Upcoming.Count > 0 ? Upcoming[0] : null;
    /// <summary>«Materiali di questa lezione»: those the engine says, in its order.</summary>
    public Values<CourseFileRow> Files { get; init; } = new([]);
    /// <summary>Its page on Webex can be looked for.</summary>
    public bool CanLink { get; init; }
    public LectureAudio? Audio { get; init; }

    /// <param name="Refused">What the engine answered to the last request to play, <see cref="Status.Ok"/> also before the first one.</param>
    /// <param name="IsAsked">It took the request, and has not said anything about it yet.</param>
    internal sealed record Source(CourseModel? Course, WatchlistModel? Watchlist, SettingsModel? Settings, PlaybackPlayback? Playback, int Refused, bool IsAsked = false);
}

/// <summary>Where the player is. It changes every second, and only the controls show it.</summary>
/// <param name="Duration">Seconds, 0 while nobody knows.</param>
/// <param name="IsLoading">There is nothing to see yet, or nothing more.</param>
internal sealed record LectureClock(double Position, double Duration, bool IsPlaying, bool IsLoading, bool CanSeek, double Speed, bool IsMuted)
{
    /// <summary>«59:31», «1:36:00».</summary>
    public static string Time(double seconds)
    {
        var time = TimeSpan.FromSeconds(Math.Max(0, Math.Floor(seconds)));
        return time.TotalHours >= 1 ? $"{(int)time.TotalHours}:{time.Minutes:00}:{time.Seconds:00}" : $"{time.Minutes}:{time.Seconds:00}";
    }
}

internal sealed class LectureBuilder(EngineText text)
{
    public string this[string key] => text[key];

    public LecturePage Build(LecturePage.Source source, string id, string? refused)
    {
        var playback = source.Playback;
        int index = Array.FindIndex(source.Course?.Lessons ?? [], lesson => lesson.Id == id);
        // A lesson added by its link can have no course: then only the Watchlist knows it.
        var saved = source.Watchlist?.Lessons.FirstOrDefault(entry => entry.Lesson.Id == id);
        var lesson = index >= 0 ? source.Course!.Lessons[index] : saved is null ? null : Same(saved.Lesson);
        string course = source.Course?.Course.ShortName ?? saved?.CourseName ?? "";
        string name = lesson is null ? playback?.Title ?? "" : Name(lesson);
        string head = lesson?.Number is { } number ? text.Format("lesson_d0a814", number) : name;
        // The engine lists them oldest first.
        LectureRow[] upcoming = index < 0 ? [] : [.. source.Course!.Lessons.Skip(index + 1).Select(Row)];
        return new LecturePage(course.Length > 0 && head.Length > 0 ? $"{course} › {head}" : course + head, lesson is null ? "" : text.Weekday(lesson.Date),
            name, course, source.Course?.Course.HueIndex ?? 0,
            lesson is null ? "" : EngineText.Join(text.Weekday(lesson.Date), lesson.Minutes is { } minutes ? PanelModelBuilder.Duration(minutes) : null,
                lesson switch
                {
                    { CheckboxVisible: false } => text["progress_unavailable_1ebaeb"],
                    { IsDone: true } => text["done_e41fd4"],
                    { Fraction: > 0, Minutes: { } all } => text.Left(all, lesson.Fraction),
                    _ => text["to_watch_771669"],
                }),
            lesson is { CheckboxVisible: true, IsDone: true }, lesson?.CheckboxEnabled == true, lesson?.InWatchlist == true,
            lesson is not null && source.Watchlist?.CanEdit == true && (saved is null || saved.CanLeave), Notice(source), new(upcoming),
            source.Course is not { } model ? "" : model.Counts is { CountsKnown: true, ToWatch: { } left }
                ? EngineText.Join(course, left > 0 ? text.Format("to_watch_bb659b", left) : text["all_done_d636f4"]) : course,
            refused ?? (playback?.Audio == PlaybackPlaybackAudio.Failed ? text["enhanced_audio_didn_t_work_for_this_lecture_you_3bc822"] : null))
        {
            Audio = LectureAudio.Of(source.Settings),
            CanLink = source.Settings?.Recordings.Access == SettingsRecordingsAccess.Ready,
            Files = new([.. (playback?.FileIds ?? []).Select(id => source.Course?.Files.FirstOrDefault(file => file.Id == id)).OfType<CourseMaterial>()
                .Where(file => !CourseFiles.IsClutter(file.Path)).Select(file => CourseBuilder.File(text, file, 0))]),
        };
    }

    private static CourseLesson Same(WatchlistLesson lesson) => new(lesson.Id, lesson.CourseId, lesson.Number, lesson.Title, lesson.Kind, lesson.Date, lesson.Minutes, lesson.Fraction,
        lesson.IsDone, lesson.IsNew, lesson.CheckboxVisible, lesson.CheckboxEnabled, lesson.InWatchlist, lesson.IsAdded, lesson.Progress);

    private string Name(CourseLesson lesson)
    {
        string name = lesson.Title.Trim();
        return lesson.Number is not { } number ? name : name.Length == 0 || name == lesson.Kind ? text.Format("lesson_d0a814", number) : text.Format("lesson_fcf7e8", number, name);
    }

    private LectureRow Row(CourseLesson lesson)
    {
        string name = lesson.Title.Trim();
        bool isNew = lesson is { IsNew: true, IsDone: false };
        return new LectureRow(lesson.Id, lesson.Number is not { } number ? name : name.Length == 0 || name == lesson.Kind ? text.Format("lesson_d0a814", number) : $"{number} · {name}", Name(lesson),
            (isNew ? text["new_75c1bb"] : "") + text.Weekday(lesson.Date), lesson.Minutes is { } minutes ? PanelModelBuilder.Duration(minutes) : "",
            isNew, lesson is { CheckboxVisible: true, IsDone: true }, lesson.CheckboxVisible, lesson.CheckboxEnabled, lesson.Number);
    }

    /// <summary>Why nothing plays, and what helps.</summary>
    private LectureNotice? Notice(LecturePage.Source source)
    {
        bool isOver = source is { Refused: not Status.Ok, Playback.Phase: PlaybackPlaybackPhase.Stopped, Settings.Recordings.Access: SettingsRecordingsAccess.NeedsSignIn or SettingsRecordingsAccess.SigningIn };
        if (source.Playback is { } playback && !isOver) return playback.Phase switch
        {
            PlaybackPlaybackPhase.Stopped => new(playback.Problem ?? text["playback_is_stopped_2e4cdc"], text["retry_98ac87"], LectureAction.Play),
            PlaybackPlaybackPhase.Browser => new(playback.Problem ?? text["playback_is_stopped_2e4cdc"], playback.BrowserUrl is null ? null : text["open_in_browser_a1ce19"], LectureAction.Browser),
            _ => null,
        };
        if (source is { IsAsked: true, Playback: null }) return null;
        return source.Settings?.Recordings switch
        {
            { Access: SettingsRecordingsAccess.SigningIn } => new(text["signing_in_to_polimi_88d6d7"], null, LectureAction.None, IsBusy: true),
            { Access: SettingsRecordingsAccess.NeedsSignIn } needed when source.Refused != Status.Ok =>
                new(needed.SignInProblem is { Length: > 0 } problem ? problem : text["sign_in_with_polimi_to_play_this_lesson_abd59b"], text["sign_in_with_polimi_569c1c"], LectureAction.SignIn),
            _ => new(text["playback_is_stopped_2e4cdc"], text["play_15ccab"], LectureAction.Play),
        };
    }
}
