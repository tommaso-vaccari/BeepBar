namespace BeepBar.App;

internal enum ShellPageKind { Home, Watchlist, News, Course, Settings, Lesson }

/// <summary>A page of the main window. Never stored: a window opens on Home, as on the Mac.</summary>
internal readonly record struct ShellPage(ShellPageKind Kind, long CourseId = 0, string LessonId = "")
{
    public static readonly ShellPage Home = new(ShellPageKind.Home);
    public static ShellPage Course(long id) => new(ShellPageKind.Course, id);
    /// <param name="course">0 for a lesson without a course.</param>
    public static ShellPage Lesson(string id, long course) => new(ShellPageKind.Lesson, course, id);
}

/// <summary>The open page and the ones behind it: the Mac's ShellRouter.</summary>
internal sealed class ShellRouter
{
    internal const int HistoryLimit = 50;
    private readonly List<ShellPage> _history = [];

    public ShellPage Page { get; private set; } = ShellPage.Home;

    /// <summary>Whether <see cref="Back"/> would lead anywhere.</summary>
    public bool CanGoBack(Func<ShellPage, bool> isValid) => _history.Exists(page => page != Page && isValid(page));

    public void Go(ShellPage target)
    {
        if (target == Page) return;
        if (_history.Count == HistoryLimit) _history.RemoveAt(0);
        _history.Add(Page);
        Page = target;
    }

    /// <summary>Another page in place of the open one, which does not go behind it: the tour leaves no trace.</summary>
    public void Replace(ShellPage target) => Page = target;

    /// <summary>To the newest page behind that <paramref name="isValid"/> accepts and that is not the open one, which would look like a dead click.</summary>
    public void Back(Func<ShellPage, bool> isValid)
    {
        while (_history.Count > 0)
        {
            var candidate = _history[^1];
            _history.RemoveAt(_history.Count - 1);
            if (candidate == Page || !isValid(candidate)) continue;
            Page = candidate;
            return;
        }
    }
}
