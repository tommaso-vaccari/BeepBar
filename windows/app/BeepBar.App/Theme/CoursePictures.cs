using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>
/// The Moodle pictures of the synced courses, as the Mac's <c>CourseArtworkCache</c>: in memory only, one attempt for
/// each address, and only for a course that something on screen shows. They go with the course, the account and the
/// university. UI thread only.
/// </summary>
/// <param name="decode">Null for what is not a picture BeepBar shows.</param>
/// <param name="dropped">A picture went, also with nothing on screen: what was made from it goes too.</param>
internal sealed class CoursePictures<T>(Func<Engine?> engine, Func<byte[], Task<T?>> decode, Action dropped) where T : class
{
    /// <summary>The Mac's limit is 48 MB, and a picture has at most 512 × 512 points: 1 MB.</summary>
    internal const int Capacity = 48;

    private sealed class Entry(string address)
    {
        public readonly string Address = address;
        public int Arrivals;
        public T? Picture;
    }

    private readonly Dictionary<long, Entry> _entries = [];
    /// <summary>The courses that were drawn: the address of one may come later, with the list or the sign-in.</summary>
    private readonly HashSet<long> _wanted = [];
    private Dictionary<long, string>? _addresses;
    private bool _isVisible;
    /// <summary>The list was being fetched when it was last read.</summary>
    private bool _wasLoading;

    /// <summary>A picture came, or went (null).</summary>
    public event Action<long, T?>? Changed;

#if DEBUG
    /// <summary>Who hears <see cref="Changed"/>: this outlives the windows, so nobody of a closed one may.</summary>
    internal string[] Listeners => [.. Changed?.GetInvocationList().Select(listener => listener.Method.DeclaringType!.FullName!) ?? []];
#endif

    /// <summary>
    /// Whether anything that shows courses is on screen. What is drawn does not tell: the tray panel keeps its tiles
    /// while it is hidden. Until then nothing is read or loaded.
    /// </summary>
    public void Show(bool visible)
    {
        _isVisible = visible;
        if (visible && _wanted.Count > 0) LoadWanted();
    }

    /// <summary>The picture of a course, null while there is none. Loads it the first time.</summary>
    public T? Of(long course)
    {
        _wanted.Add(course);
        if (_isVisible)
        {
            if (_addresses is null) ReadAddresses();
            Load(course);
        }
        return _entries.GetValueOrDefault(course)?.Picture;
    }

    public void Published(int kind)
    {
        if (kind == EngineEventKind.CourseImages) TakeAll();
        if (kind is not (EngineEventKind.Courses or EngineEventKind.Account)) return;
        _addresses = null;
        if (_isVisible) LoadWanted();
        else if (kind == EngineEventKind.Account && _entries.Count > 0) ReadAddresses(); // the pictures of an account go with it
    }

    private void LoadWanted()
    {
        if (_addresses is null) ReadAddresses();
        foreach (long course in _wanted.ToArray()) Load(course);
    }

    private void Load(long course)
    {
        if (_entries.Count >= Capacity || _entries.ContainsKey(course) || !_addresses!.TryGetValue(course, out string? address)) return;
        // Refused before the sign-in: asked for again with the next event.
        if (engine()?.LoadCourseImage(course) == Status.Ok) _entries[course] = new Entry(address);
    }

    private void ReadAddresses()
    {
        CoursesModel? courses = null;
        try { engine()?.Read(0, out courses); }
        catch (System.Text.Json.JsonException) { }
        // A list that was just confirmed is the one moment to try again for what did not come: once, never on a timer (#918 A11-F04).
        if (courses is { IsLoading: false, Freshness: CoursesFreshness.Current } && _wasLoading)
            foreach (var (course, entry) in _entries.ToArray())
                if (entry.Picture is null) _entries.Remove(course);
        _wasLoading = courses?.IsLoading ?? _wasLoading;
        _addresses = courses?.Courses.Where(course => course is { IsEnabled: true, ImageUrl: not null }).ToDictionary(course => course.Id, course => course.ImageUrl!) ?? [];
        // Who hears that a picture went asks for the next one.
        foreach (var (course, entry) in _entries.ToArray())
        {
            if (_addresses.TryGetValue(course, out string? address) && address == entry.Address) continue;
            _entries.Remove(course);
            if (entry.Picture is null) continue;
            dropped();
            Changed?.Invoke(course, null);
        }
    }

    private void TakeAll()
    {
        foreach (var (course, entry) in _entries.ToArray())
        {
            // One may follow another: the first can be of the address before this one.
            if (engine()?.TakeCourseImage(course, out var bytes) != Status.Ok || bytes is null) continue;
            _ = ShowAsync(course, entry, ++entry.Arrivals, bytes);
        }
    }

    private async Task ShowAsync(long course, Entry entry, int arrival, byte[] bytes)
    {
        var picture = await decode(bytes);
        // It may have gone, or changed, in the meantime.
        if (picture is null || !_entries.TryGetValue(course, out var current) || current != entry || arrival != entry.Arrivals) return;
        entry.Picture = picture;
        Changed?.Invoke(course, picture);
    }
}
