using System.Globalization;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

internal enum TimerButton { Pause, Resume, Skip, Stop, Reset, Close, StartStudying, StartAgain }

/// <summary>
/// What a session that is not idle shows, apart from the time, which moves by itself. A record with value equality: the
/// controls are made again only when this changes, never for a tick (#951).
/// </summary>
/// <param name="Head">The phase of a Pomodoro, else the mode; time is up or break is over once nothing counts, as on the Mac.</param>
/// <param name="State">Paused, else empty.</param>
/// <param name="Position">«Study 2 of 4», Pomodoro only.</param>
/// <param name="Next">What follows and whether it starts by itself, Pomodoro only.</param>
internal sealed record TimerContent(StudyTimerState Session, string Head, string State, string Position, string Next, Values<TimerButton> Buttons);

/// <summary>
/// The study timer without controls (#951). No rule of the phases lives here: the engine decides what happens when;
/// this only turns STUDY_TIMER and the clock into texts, as `StudyTimerText.swift` does on the Mac.
/// </summary>
internal static class TimerModel
{
    /// <summary>A length typed by the student: a whole number within the engine's limits, else null (nothing starts).</summary>
    public static int? CustomMinutes(double value, StudyTimerRange range) =>
        value == Math.Round(value) && value >= range.Min && value <= range.Max ? (int)value : null;

    public static int? CustomMinutes(string? typed, StudyTimerRange range) =>
        double.TryParse(typed, NumberStyles.Integer, CultureInfo.CurrentCulture, out double value) ? CustomMinutes(value, range) : null;

    /// <summary>A session a start would end; a finished countdown is replaced without asking.</summary>
    public static bool IsReplaceable(StudyTimerModel? model) =>
        model is { State: StudyTimerState.Running or StudyTimerState.Paused or StudyTimerState.AwaitingStart };

    public static bool IsActive(StudyTimerModel? model) => model is { State: not StudyTimerState.Idle };

    /// <summary>
    /// The seconds on screen, by the rules of the C API: a running countdown or phase is what is left, rounded up and
    /// kept within the length of the phase; a running stopwatch what went by; else the stored value.
    /// </summary>
    public static long Seconds(StudyTimerModel model, DateTimeOffset now) => model switch
    {
        { State: StudyTimerState.Running, EndsAt: { } end } => Math.Clamp((long)Math.Ceiling((end - now).TotalSeconds), 0, model.DurationSeconds ?? long.MaxValue),
        { State: StudyTimerState.Running, CountsFrom: { } from } => Math.Max(0, (long)Math.Floor((now - from).TotalSeconds)),
        _ => model.RemainingSeconds ?? model.ElapsedSeconds ?? 0,
    };

    /// <summary>How long the time on screen stays true: the one tick is set for then, not at a fixed rate.</summary>
    public static TimeSpan UntilNext(StudyTimerModel model, DateTimeOffset now)
    {
        var to = model.EndsAt is { } end ? end - now : model.CountsFrom is { } from ? from - now : TimeSpan.Zero;
        long part = to.Ticks % TimeSpan.TicksPerSecond;
        if (part <= 0) part += TimeSpan.TicksPerSecond;
        // A little after the change: a timer of Windows can fire a few milliseconds early.
        return TimeSpan.FromTicks(part) + TimeSpan.FromMilliseconds(20);
    }

    /// <summary>How much of the phase is over, 0 to 1; null for a stopwatch, which has no end.</summary>
    public static double? Progress(StudyTimerModel model, DateTimeOffset now) =>
        model.DurationSeconds is { } length && length > 0 ? Math.Clamp(1 - (double)Seconds(model, now) / length, 0, 1) : null;

    /// <summary>«04:59», «24:59», «1:05:00», as `StudyTimerFormat.clock` on the Mac.</summary>
    public static string Clock(long seconds) => seconds >= 3600
        ? string.Create(CultureInfo.InvariantCulture, $"{seconds / 3600}:{seconds / 60 % 60:00}:{seconds % 60:00}")
        : string.Create(CultureInfo.InvariantCulture, $"{seconds / 60:00}:{seconds % 60:00}");

    public static string ModeName(StudyTimerMode mode, Func<string, string> text) => text(mode switch
    {
        StudyTimerMode.Countdown => "timer_330437",
        StudyTimerMode.Stopwatch => "stopwatch_1e7b75",
        _ => "pomodoro_450028",
    });

    public static string PhaseName(StudyTimerPhase phase, Func<string, string> text) => text(phase switch
    {
        StudyTimerPhase.Study => "study_ec2e3e",
        StudyTimerPhase.ShortBreak => "short_break_e197a5",
        _ => "long_break_5416ae",
    });

    /// <summary>Null when idle.</summary>
    public static TimerContent? Content(StudyTimerModel? model, Func<string, string> text)
    {
        if (model is not { State: not StudyTimerState.Idle, Mode: { } mode }) return null;
        var phase = model.Phase;
        string head = phase is { } at ? PhaseName(at, text) : ModeName(mode, text);
        string state = model.State == StudyTimerState.Paused ? text("paused_337f86") : "";
        // Once nothing counts the headline says why, and there is no time under it.
        if (model.State == StudyTimerState.Finished) head = text("time_is_up_ccfe50");
        if (model.State == StudyTimerState.AwaitingStart) head = text("break_is_over_fd229d");
        string position = "", next = "";
        if (mode == StudyTimerMode.Pomodoro)
        {
            var rhythm = model.Pomodoro;
            bool studies = phase == StudyTimerPhase.Study;
            // The engine counts the studies that are over since the last long break: a study, running or waiting, is the next one.
            long current = Math.Clamp(model.CompletedStudies + (studies ? 1 : 0), 1, rhythm.LongBreakEvery);
            position = string.Format(text("study_of_6d2781"), current, rhythm.LongBreakEvery);
            if (model.State != StudyTimerState.AwaitingStart)
                next = !studies ? text("then_study_when_you_start_it_678461")
                    : model.CompletedStudies + 1 >= rhythm.LongBreakEvery ? string.Format(text("then_min_long_break_starts_by_itself_4bba29"), rhythm.LongBreakMinutes)
                    : string.Format(text("then_min_short_break_starts_by_itself_b6cec5"), rhythm.ShortBreakMinutes);
        }
        TimerButton[] buttons = model.State switch
        {
            StudyTimerState.Finished => [TimerButton.StartAgain, TimerButton.Close],
            StudyTimerState.AwaitingStart => [TimerButton.StartStudying, TimerButton.Stop],
            _ => [
                model.State == StudyTimerState.Paused ? TimerButton.Resume : TimerButton.Pause,
                .. mode == StudyTimerMode.Pomodoro ? new[] { TimerButton.Skip } : [],
                mode == StudyTimerMode.Stopwatch ? TimerButton.Reset : TimerButton.Stop,
            ],
        };
        return new(model.State, head, state, position, next, new(buttons));
    }

    public static string ButtonText(TimerButton button, Func<string, string> text) => text(button switch
    {
        TimerButton.Pause => "pause_400251",
        TimerButton.Resume => "resume_2f25ef",
        TimerButton.Skip => "skip_48b3ff",
        TimerButton.Stop => "stop_510798",
        TimerButton.Reset => "reset_bc10cc",
        TimerButton.Close => "close_c35e5c",
        TimerButton.StartAgain => "start_again_44f184",
        _ => "start_studying_761956",
    });

    /// <summary>For a screen reader: «Study timer: Study, 24:59 left».</summary>
    public static string Spoken(StudyTimerModel model, DateTimeOffset now, Func<string, string> text)
    {
        if (Content(model, text) is not { } content) return text("study_timer_35deec");
        string time = Clock(Seconds(model, now));
        return string.Format(text("study_timer_1d9836"), content.State.Length > 0 ? $"{content.Head}, {content.State}" : content.Head,
            string.Format(text(model.Mode == StudyTimerMode.Stopwatch ? "elapsed_f950da" : "left_120022"), time));
    }

    /// <summary>The notification area's tooltip while a session is there; null when idle, which leaves it as it was.</summary>
    public static string? Tooltip(StudyTimerModel? model, DateTimeOffset now, Func<string, string> text)
    {
        if (Content(model, text) is not { } content) return null;
        if (content.Session is StudyTimerState.Finished or StudyTimerState.AwaitingStart) return $"BeepBar · {content.Head}";
        string line = $"BeepBar · {content.Head} {Clock(Seconds(model!, now))}";
        return content.State.Length > 0 ? $"{line} · {content.State}" : line;
    }

    /// <summary>What a start would replace, for the question: the phase of a Pomodoro, else the mode, as on the Mac.</summary>
    public static string Current(StudyTimerModel model, Func<string, string> text) =>
        model.Phase is { } phase ? PhaseName(phase, text) : model.Mode is { } mode ? ModeName(mode, text) : "";
}
