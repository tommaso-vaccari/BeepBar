namespace BeepBar.App;

/// <summary>Where a pointer pressed, in the units of the window, and how far the second click of a double click may land from it.</summary>
internal readonly record struct PointerSpot(double X, double Y, double Reach);

/// <summary>
/// A lesson that is marked as done can leave its place to the next one under the pointer, and the second click of a double click
/// would mark that one too, with nobody the wiser. Only that click is dropped: on another lesson, within the double click time and
/// where the one before landed. A box aimed at elsewhere, the keys and a menu are answers of their own. UI thread only.
/// </summary>
internal sealed class LessonClicks(TimeProvider time, TimeSpan doubleClick)
{
    private (string Lesson, PointerSpot At)? _last;
    private long _clicked;

    /// <summary>False for a click that was meant for the lesson before.</summary>
    /// <param name="at">Where the pointer pressed; null from the keys, a menu or automation.</param>
    public bool Counts(string lesson, PointerSpot? at)
    {
        if (at is not { } spot) return true;
        bool isMeant = _last is not { } last || last.Lesson == lesson || time.GetElapsedTime(_clicked) >= doubleClick
            || Math.Abs(spot.X - last.At.X) > spot.Reach || Math.Abs(spot.Y - last.At.Y) > spot.Reach;
        // From the click that counted: a student who goes down a list with quick clicks is not left without an answer.
        if (isMeant) (_last, _clicked) = ((lesson, spot), time.GetTimestamp());
        return isMeant;
    }
}
