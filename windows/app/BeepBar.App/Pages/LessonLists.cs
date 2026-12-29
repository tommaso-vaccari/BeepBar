namespace BeepBar.App;

/// <summary>
/// When a page asks the engine for the lists of the lessons (#925, #933). The engine reads them, also the saved ones,
/// only when somebody asks. As on the Mac: once per opening, then only for a course that was not wanted before, another
/// account, or the archive being reachable again. Never on every event: the answers are events, and asking again queues
/// the lists that failed. Who asks calls <see cref="Forget"/> when the page opens or closes and while the archive cannot
/// answer (recordings off, signing in, waiting for the sign-in).
/// </summary>
internal sealed class LessonLists
{
    /// <summary>For whom, and for which courses; null until asked.</summary>
    private (long? Account, HashSet<long> Wanted)? _asked;

    public void Forget() => _asked = null;

    /// <param name="send">False when the engine did not take the request, which is then made again.</param>
    public void Ask(long? account, IEnumerable<long> wanted, Func<bool> send)
    {
        var courses = wanted.ToHashSet();
        if (_asked is { } asked && asked.Account == account)
        {
            if (courses.IsSubsetOf(asked.Wanted)) return;
            courses.UnionWith(asked.Wanted);
        }
        if (send()) _asked = (account, courses);
    }
}
