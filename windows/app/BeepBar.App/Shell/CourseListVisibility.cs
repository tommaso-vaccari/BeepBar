using BeepBar.Core.Interop;

namespace BeepBar.App;

/// <summary>What lists courses. The first run is one too: on the Mac it is the same window as the app.</summary>
[Flags]
internal enum CourseSurface { Window = 1, TrayPanel = 2, FirstRun = 4 }

/// <summary>
/// Tells the engine whether a list of courses is on screen, as the Mac's <c>windowOpened</c> and <c>windowClosed</c> do.
/// Until it hears so after a launch or a sign-in, the engine reads no list and does not check the folder; while nothing
/// is visible it asks the network for nothing. One for the process: a rebuild of the views changes nothing, and the
/// engine keeps what it was told across sign-outs and another university. UI thread only.
/// </summary>
/// <param name="changed">Whether anything that lists courses is on screen, when that changes.</param>
internal sealed class CourseListVisibility(Func<Engine?> engine, Action<bool>? changed = null)
{
    private CourseSurface _visible;
    private bool _told;

    public void Show(CourseSurface surface, bool visible)
    {
        bool before = _visible != 0;
        _visible = visible ? _visible | surface : _visible & ~surface;
        Tell();
        if (_visible != 0 != before) changed?.Invoke(!before);
    }

    /// <summary>A surface may have appeared before the engine was there.</summary>
    public void EngineStarted() => Tell();

    // Only changes are sent: each "visible" makes the engine read the saved list again. A refused one is not
    // remembered (the engine refuses only while it shuts down).
    private void Tell()
    {
        bool visible = _visible != 0;
        if (visible != _told && engine()?.SetCourseListVisible(visible) == Status.Ok) _told = visible;
    }
}
