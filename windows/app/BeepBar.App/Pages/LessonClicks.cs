namespace BeepBar.App;

/// <summary>
/// A lesson that is marked as done can leave its place to the next one under the pointer, and the second click of a double click
/// would mark that one too, with nobody the wiser. Two clicks on the same lesson are two answers. UI thread only.
/// </summary>
internal sealed class LessonClicks(TimeProvider time, TimeSpan doubleClick)
{
    private string? _last;
    private long _clicked;

    /// <summary>False for a click that was meant for the lesson before.</summary>
    public bool Counts(string lesson)
    {
        bool isMeant = _last is null || _last == lesson || time.GetElapsedTime(_clicked) >= doubleClick;
        // From the click that counted: a student who goes down a list with quick clicks is not left without an answer.
        if (isMeant) (_last, _clicked) = (lesson, time.GetTimestamp());
        return isMeant;
    }
}
