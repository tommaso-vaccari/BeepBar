namespace BeepBar.App;

/// <summary>What a click asked of a lesson: ticked, unticked, or put back as before the tick.</summary>
internal enum TickKind { Done, NotDone, Undo }

/// <summary>The last outcome of one lesson in the engine's TICKS model.</summary>
internal sealed record TickOutcome(string LessonId, ulong Serial, bool Saved, bool CanUndo);

/// <summary>The engine's TICKS model: nothing before <see cref="Since"/> holds any more, <see cref="Last"/> is the last number given.</summary>
internal sealed record TickState(ulong Since, ulong Last, IReadOnlyList<TickOutcome> Lessons);

internal enum TickClick
{
    /// <summary>Nothing was asked: the lesson already waits, or the page is of another history.</summary>
    Ignored,
    Refused,
    Sent,
}

internal enum TickError { Refused, NotSaved, NotUndone }

/// <summary>
/// What one page knows of the ticks it asked for (#918 A14-F01, A14-F03, P2-1). The engine says how each one ended, in
/// TICKS: nothing is guessed from HOME, WATCHLIST or the account, and nothing waits on a clock, because every accepted
/// command ends saved, failed or with its history cleared. A page reads TICKS before its document, so the document is
/// never older than what it draws, and one page has one of these. Based on #1008 and #1012 by Codex (Astra 6.2). UI thread only.
/// </summary>
internal sealed class TickWatch
{
    private readonly record struct Wait(ulong Seen, TickKind Kind);

    private readonly Dictionary<string, Wait> _waits = [];
    private ulong _drawn;
    private string? _last;

    /// <summary>The lesson that was saved and can be put back, with the number of that outcome: «Fatta» with «Annulla».</summary>
    public (string LessonId, ulong Serial)? Offer { get; private set; }
    public TickError? Error { get; private set; }
    public bool Waits(string lesson) => _waits.ContainsKey(lesson);

    /// <summary>The page read with this TICKS.since is on screen.</summary>
    public void Drawn(ulong since) => _drawn = since;

    /// <param name="now">TICKS read at the click, null when it cannot be read.</param>
    /// <param name="send">Gives the command to the engine; false when it refuses it.</param>
    public TickClick Click(string lesson, TickKind kind, TickState? now, Func<bool> send)
    {
        if (_waits.ContainsKey(lesson)) return TickClick.Ignored;
        if (now is not null && now.Since != _drawn)
        {
            Forget();
            return TickClick.Ignored;
        }
        if (now is null || !send())
        {
            // A refused «Annulla» keeps its offer.
            Error = kind == TickKind.Undo ? TickError.NotUndone : TickError.Refused;
            if (kind != TickKind.Undo) Offer = null;
            return TickClick.Refused;
        }
        (_waits[lesson], _last, Error, Offer) = (new(now.Last, kind), lesson, null, null);
        return TickClick.Sent;
    }

    /// <param name="now">TICKS, null when it cannot be read: everything stays as it is.</param>
    /// <param name="isDone">Whether the page's document says the lesson is done, null when it does not have it.</param>
    public void Read(TickState? now, Func<string, bool?> isDone)
    {
        if (now is null) return;
        // The history was cleared: what was asked before has no outcome, and its «Annulla» is gone.
        foreach (var lesson in _waits.Where(wait => now.Since > wait.Value.Seen).Select(wait => wait.Key).ToArray()) _waits.Remove(lesson);
        if (Offer is { } old && now.Since > old.Serial) Offer = null;

        bool failed = false;
        foreach (var outcome in now.Lessons.OrderBy(outcome => outcome.Serial))
        {
            // A newer outcome of the offered lesson: the engine's «Annulla» is of another tick now.
            if (Offer is { } offer && offer.LessonId == outcome.LessonId && outcome.Serial > offer.Serial) Offer = null;
            if (!_waits.TryGetValue(outcome.LessonId, out var wait) || outcome.Serial <= wait.Seen) continue;
            _waits.Remove(outcome.LessonId);
            if (!outcome.Saved)
            {
                failed = true;
                Error = wait.Kind == TickKind.Undo ? TickError.NotUndone : TickError.NotSaved;
                Offer = wait.Kind == TickKind.Undo && outcome.CanUndo ? (outcome.LessonId, outcome.Serial) : null;
            }
            else if (wait.Kind != TickKind.Done) { if (!failed) Error = null; }
            else if (outcome.LessonId == _last && Error is null && outcome.CanUndo && isDone(outcome.LessonId) != false) Offer = (outcome.LessonId, outcome.Serial);
        }
    }

    /// <summary>The message was closed.</summary>
    public void Dismiss() => (Offer, Error) = (null, null);

    /// <summary>The page closed, or the engine started again.</summary>
    public void Forget()
    {
        _waits.Clear();
        (Offer, Error, _last) = (null, null, null);
    }
}
