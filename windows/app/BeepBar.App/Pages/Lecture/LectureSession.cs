using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

internal enum LectureSignal
{
    /// <summary>The stream is there: how long it is and how fast it can go are known.</summary>
    Opened,
    Playing,
    Paused,
    /// <summary>It waits for data.</summary>
    Waiting,
    /// <summary>Another second.</summary>
    Ticked,
    Ended,
    /// <summary>The play button of Windows was pressed: the player leaves it to the page.</summary>
    PlayAsked,
}

/// <summary>What plays one stream. Its events come on the UI thread, and none about a stream that was replaced.</summary>
internal interface ILecturePlayer
{
    event Action<LectureSignal>? Signalled;
    event Action<PlaybackFailure>? Failed;
    double Position { get; }
    /// <summary>Seconds, 0 while it is not known.</summary>
    double Duration { get; }
    bool IsMuted { get; set; }
    /// <summary>Whether the open stream can play at this speed.</summary>
    bool Supports(double speed);
    /// <param name="shows">The media controls of Windows show it.</param>
    void Load(Uri stream, double startAt, double speed, bool plays, bool shows, string title, string course);
    void Play();
    void Pause();
    void Seek(double position);
    void SetSpeed(double speed);
    void Unload();
}

/// <summary>What the page of a lecture asks the app for.</summary>
internal sealed class LectureHost
{
    public required Action<ShellPage> Go { get; init; }
    public required Action<string> OpenBrowser { get; init; }
    /// <summary>Shows a file in Explorer, or opens it.</summary>
    public required Action<string, bool> ShowFile { get; init; }
    public LessonLinks? Links { get; init; }
    public required Func<PlayerPreferences> Read { get; init; }
    public required Action<PlayerPreferences> Save { get; init; }
}

/// <summary>
/// The page of a lecture without its controls. The engine finds the stream and keeps the place; the player plays it; this
/// tells one what the other does. UI thread only.
/// </summary>
/// <param name="engine">Null until the engine runs, and with a Core that has none.</param>
internal sealed class LectureSession(Func<Engine?> engine, LectureBuilder builder, ILecturePlayer player, LectureHost host, TimeProvider time, IUiDispatcher ui) : IFilePreviews
{
    /// <summary>The numbers are the Mac's (RecordingStreamPolicy): change both.</summary>
    internal static readonly TimeSpan StaleAfterPause = TimeSpan.FromMinutes(10), StallThreshold = TimeSpan.FromSeconds(15);
    /// <summary>A stream that is to play has this long to show its first picture. The Mac's RecordingStreamPolicy.startThreshold.</summary>
    internal static readonly TimeSpan StartThreshold = TimeSpan.FromSeconds(30);
    /// <summary>How often the engine hears where a playing lecture is.</summary>
    internal static readonly TimeSpan ReportInterval = TimeSpan.FromSeconds(5);
    private const string NotSaved = "couldn_t_save_the_lesson_status_try_again_f8727e", NotWatched = "couldn_t_save_the_watchlist_try_again_3740d8";

    private Action<LecturePage>? _draw;
    private Action<LectureClock>? _tick;
    private string _id = "";
    private long _course;
    private LecturePage.Source _source = new(null, null, null, null, Status.Ok);
    private string? _problem;
    /// <summary>Only for what was not saved: this page has no «Annulla».</summary>
    private readonly TickWatch _ticks = new();
    private long _since;
    public LecturePage? Shown { get; private set; }
    /// <summary>The link is on the clipboard.</summary>
    public event Action? Copied;
    /// <summary>Whether the window has the keyboard.</summary>
    public bool IsActive { get; private set; } = true;
    public void Activated(bool active) => IsActive = active;
    public LectureClock Clock { get; private set; } = new(0, 0, false, false, false, 1, false);

    /// <summary>The number the engine gave to the stream in the player, 0 without one.</summary>
    private long _stream;
    /// <summary>The student wants it to play: a fresh stream goes on by itself, unless the old one was paused.</summary>
    private bool _plays;
    private bool _isPlaying, _isWaiting, _isOpen, _hasPlayed;
    /// <summary>The stream in the player has played: until then its pauses are not the student's.</summary>
    private bool _ran;
    /// <summary>The player stands where the engine asked. Before, its position is no place to remember.</summary>
    private bool _isThere;
    private double _startAt, _position;
    /// <summary>The page has not been told anything yet.</summary>
    private bool _isNew;
    private long _pausedAt, _reportedAt;
    private ITimer? _stall;
    /// <summary>The stream an agent asked for, until its page opens. The engine gives the same lecture higher numbers as it goes on.</summary>
    private long _asked;

    /// <param name="draw">Gets the page now and whenever it changes, until <see cref="Close"/>.</param>
    /// <param name="tick">Gets where the player is, each second.</param>
    public void Open(string id, long course, Action<LecturePage> draw, Action<LectureClock> tick)
    {
        Close();
        (_id, _course, _draw, _tick, _plays, _isNew) = (id, course, draw, tick, true, true);
        player.Signalled += Heard;
        player.Failed += Broke;
        Start(asks: _asked == 0 || !(Mine(Read<PlaybackModel>()?.Playback)?.StreamId >= _asked));
        _asked = 0;
        ListFiles(_course);
    }

    /// <summary>The engine reads the files of the course whose page is on screen, now and after every sync.</summary>
    private void ListFiles(long course)
    {
        if (_course != 0) engine()?.ShowCourseFiles(course);
    }

    /// <summary>The student left the page: that is the end of the lecture, also for the engine.</summary>
    public void Close()
    {
        if (_draw is null) return;
        if (Mine(Read<PlaybackModel>()?.Playback) is { } playback) engine()?.ReportPlayback(playback.StreamId, PlaybackReportKind.Closed, Place, player.Duration);
        ListFiles(0);
        host.Links?.Quiet();
        player.Signalled -= Heard;
        player.Failed -= Broke;
        if (_stream == 0) player.Unload(); // it has one made ready
        Drop();
        (_draw, _tick, Shown, _problem, _id) = (null, null, null, null, "");
        _ticks.Forget();
        _source = new(null, null, null, null, Status.Ok);
    }

    /// <summary>The engine started after the page opened.</summary>
    public void EngineStarted()
    {
        if (_draw is null) return;
        Start();
        ListFiles(_course);
    }

    /// <summary>The engine published something of this <see cref="EngineEventKind"/>.</summary>
    public void Published(int kind)
    {
        if (_draw is null || kind is not (EngineEventKind.Recordings or EngineEventKind.Courses or EngineEventKind.Account or EngineEventKind.Settings)) return;
        bool waited = _source is { Refused: not Status.Ok, Settings.Recordings.Access: not SettingsRecordingsAccess.Ready };
        ReadAll(_source.Refused, _source.IsAsked && kind != EngineEventKind.Recordings);
        // The files were refused before, or dropped with the folder they were in. A reading that failed would fail for ever.
        if (kind != EngineEventKind.Recordings && _source.Course?.Materials is { IsLoaded: false, IsLoading: false, Problem: null }) ListFiles(_course);
        // It was refused for want of a sign-in, which is there now.
        if (waited && _source.Settings?.Recordings.Access == SettingsRecordingsAccess.Ready) { Start(); return; }
        Follow();
        Refresh();
    }

    // ----- The stream -----

    /// <summary>An agent has opened a lecture. Its page takes the stream already on its way, which starts where the agent said.</summary>
    /// <returns>The page to show, null when the lecture is gone.</returns>
    public ShellPage? TakeAsked()
    {
        if (Read<PlaybackModel>()?.Playback is not { } playback) return null;
        if (_draw is null || playback.LessonId != _id)
        {
            _asked = playback.StreamId;
            return ShellPage.Lesson(playback.LessonId, playback.CourseId ?? 0);
        }
        // The event about the recordings may still be on its way: what was read before is the stream of the pause.
        ReadAll(Status.Ok, isAsked: true);
        Follow();
        if (!_plays) Play();
        Refresh();
        return ShellPage.Lesson(_id, _course);
    }

    private void Start(bool asks = true)
    {
        int status = asks ? engine()?.OpenPlayback(_id, _course) ?? Status.State : Status.Ok;
        ReadAll(status, isAsked: status == Status.Ok);
        Follow();
        Refresh();
    }

    /// <summary>Gives the player the stream that the engine has found.</summary>
    private void Follow()
    {
        if (_source.Playback is not { } playback)
        {
            if (_stream != 0) Drop(); // signed out, or the recordings were turned off
            return;
        }
        if (playback.Phase is PlaybackPlaybackPhase.Browser or PlaybackPlaybackPhase.Stopped)
        {
            if (_stream == 0) return;
            double at = _isThere ? _position : _startAt;
            Drop(); // a stream that hangs would keep the screen on
            _position = at; // still shown
            return;
        }
        if (playback is not { Phase: PlaybackPlaybackPhase.Ready, StreamUrl: { } url } || playback.StreamId == _stream) return;
        Stop(ref _stall);
        // The engine heard where the lecture was some seconds ago; the player knows, unless it has given up.
        double from = !playback.KeepsPlace || _stream == 0 ? playback.StartAt ?? 0 : _isThere ? _isOpen ? player.Position : _position : _startAt;
        (_stream, _startAt, _isThere, _isOpen, _isPlaying, _isWaiting, _ran) = (playback.StreamId, from, from <= 0, false, false, false, false);
        var chosen = host.Read();
        if (!Uri.TryCreate(url, UriKind.Absolute, out var stream) || stream.Scheme is not ("https" or "http")) { Broke(PlaybackFailure.Permanent); return; }
        var page = builder.Build(_source, _id, null);
        if (_plays) WatchStart(); // before Load: a player that fails inside it stops the wait
        player.Load(stream, _startAt, chosen.Speed, _plays, chosen.MediaControls, page.Name, page.Course);
    }

    private void Drop()
    {
        Stop(ref _stall);
        if (_stream != 0) player.Unload();
        (_stream, _isOpen, _isPlaying, _isWaiting, _isThere, _hasPlayed, _ran, _position, _startAt) = (0, false, false, false, false, false, false, 0, 0);
    }

    /// <summary>Negative while the player has not reached the place it was asked for: 0 would lose the one that was kept.</summary>
    private double Place => _isThere ? _position : -1;

    private void Heard(LectureSignal signal)
    {
        if (_stream == 0) return;
        _position = player.Position;
        if (_position >= _startAt) _isThere = true;
        switch (signal)
        {
            case LectureSignal.PlayAsked:
                if (!_plays) Play();
                break;
            case LectureSignal.Opened:
                _isOpen = true;
                if (!player.Supports(host.Read().Speed)) player.SetSpeed(Speed);
                break;
            case LectureSignal.Playing:
                Stop(ref _stall);
                (_isOpen, _isPlaying, _isWaiting, _hasPlayed, _ran, _plays) = (true, true, false, true, true, true);
                Report(PlaybackReportKind.Playing);
                break;
            case LectureSignal.Paused:
                (_isPlaying, _isWaiting) = (false, false);
                // While a stream opens the player stands still on its own: the wait for the first picture goes on.
                if (!_ran) break;
                Stop(ref _stall);
                (_plays, _pausedAt) = (false, time.GetTimestamp());
                Report(PlaybackReportKind.Paused);
                break;
            case LectureSignal.Waiting:
                _isWaiting = true;
                // A dead address often says nothing: it only stops giving data.
                if (_ran && _stall is null) Watch(StallThreshold, () => _isWaiting);
                break;
            case LectureSignal.Ticked:
                if (_isPlaying && time.GetElapsedTime(_reportedAt) >= ReportInterval) Report(PlaybackReportKind.Playing);
                break;
            case LectureSignal.Ended:
                (_isPlaying, _isWaiting, _plays, _position, _pausedAt) = (false, false, false, Math.Max(_position, player.Duration), time.GetTimestamp());
                Report(PlaybackReportKind.Paused);
                break;
        }
        Tick();
    }

    /// <summary>
    /// The one timer of a stream: before its first picture and after it are never waited for together. When it is due it
    /// counts only if the stream is still that one and still stuck.
    /// </summary>
    private void Watch(TimeSpan limit, Func<bool> isStuck)
    {
        Stop(ref _stall);
        long stream = _stream;
        _stall = time.CreateTimer(_ => ui.TryEnqueue(() => { if (_stream == stream && isStuck()) Broke(PlaybackFailure.Recoverable); }), null, limit, Timeout.InfiniteTimeSpan);
    }

    /// <summary>Without it a server that accepts and says nothing keeps the page loading for ever (#918 P2-4).</summary>
    private void WatchStart() => Watch(StartThreshold, () => !_ran && _plays);

    private void Report(PlaybackReportKind kind)
    {
        _reportedAt = time.GetTimestamp();
        engine()?.ReportPlayback(_stream, kind, Place, player.Duration);
    }

    /// <summary>The engine asks for another stream, or gives up: either way it says so.</summary>
    private void Broke(PlaybackFailure cause)
    {
        if (_stream == 0) return;
        Stop(ref _stall);
        // As on the Mac: once the stream is open the engine gets a place, 0 too, and tries a new address; without one it opens the browser.
        bool wasOpen = _isOpen;
        (_isOpen, _isPlaying, _isWaiting) = (false, false, false);
        engine()?.ReportPlaybackFailure(_stream, cause, _hasPlayed || wasOpen || _isThere && _position > 0 ? Math.Max(_position, _isThere ? 0 : _startAt) : -1);
        ReadAll(_source.Refused);
        Tick();
    }

    // ----- The controls -----

    public void PlayOrPause()
    {
        if (_plays && _source.Playback is { Phase: not PlaybackPlaybackPhase.Stopped })
        {
            (_plays, _pausedAt) = (false, time.GetTimestamp()); // also while the stream is on its way, and before the player says so
            if (_stream != 0) player.Pause();
        }
        else Play();
    }

    private void Play()
    {
        if (_source.Playback is null or { Phase: PlaybackPlaybackPhase.Stopped }) { _plays = true; Start(); return; }
        _plays = true;
        if (_stream == 0 || _source.Playback.Phase != PlaybackPlaybackPhase.Ready) return; // the next stream starts by itself
        bool isOver = player.Duration > 0 && _position >= player.Duration - 1;
        if (_ran && time.GetElapsedTime(_pausedAt) >= StaleAfterPause)
        {
            if (isOver) _position = 0;
            Broke(PlaybackFailure.Stale);
            return;
        }
        if (isOver) Seek(0);
        if (!_ran) WatchStart(); // paused while it opened: the wait starts again from this Play
        player.Play();
    }

    public void Skip(double seconds) => Seek(Clock.Position + seconds);

    public void Seek(double position)
    {
        if (!Clock.CanSeek) return;
        _position = Math.Clamp(position, 0, player.Duration);
        _isThere = true;
        _startAt = 0; // the student chose another place
        player.Seek(_position);
        if (_isPlaying) Report(PlaybackReportKind.Playing); // a pause was reported, and leaving the page will be
        Tick();
    }

    /// <summary>The speeds that can be chosen now.</summary>
    public IEnumerable<double> Speeds => PlayerPreferences.Speeds.Where(speed => !_isOpen || player.Supports(speed));

    /// <summary>The one the student chose, or the nearest that this stream has.</summary>
    private double Speed => Speeds.DefaultIfEmpty(1).MinBy(speed => Math.Abs(speed - host.Read().Speed));

    public void SetSpeed(double speed)
    {
        if (!PlayerPreferences.Speeds.Contains(speed)) return;
        host.Save(host.Read() with { Speed = speed });
        if (_stream != 0) player.SetSpeed(speed);
        Tick();
    }

    /// <summary>The next speed up or down.</summary>
    public void Step(int by)
    {
        double[] speeds = [.. Speeds];
        int at = Array.IndexOf(speeds, Speed);
        if (at >= 0 && at + by >= 0 && at + by < speeds.Length) SetSpeed(speeds[at + by]);
    }

    public void SetAudio(AudioKind kind) => Ask("operation_failed_try_again_d9a59d", live => live.SetAudio(kind));

    public void ToggleMute()
    {
        player.IsMuted = !player.IsMuted;
        Tick();
    }

    // ----- The page -----

    /// <summary>What the button of the message says.</summary>
    public void Act()
    {
        switch (Shown?.Notice?.Action)
        {
            case LectureAction.SignIn: engine()?.SignInToRecordings(); break;
            case LectureAction.Play:
                Play();
                // The lecture had stopped because the sign-in is over.
                if (_source is { Refused: not Status.Ok, Playback: not null, Settings.Recordings.Access: SettingsRecordingsAccess.NeedsSignIn }) engine()?.SignInToRecordings();
                break;
            case LectureAction.Browser when _source.Playback?.BrowserUrl is { } address: host.OpenBrowser(address); break;
        }
    }

    public void Go(LectureRow lesson) => host.Go(ShellPage.Lesson(lesson.Id, _course));

    public void Next()
    {
        if (Shown?.Next is { } next) Go(next);
    }

    public void MarkDone()
    {
        if (Shown is { CanCheck: true } page) Tick(_id, !page.IsDone);
    }

    public void Tick(LectureRow lesson)
    {
        if (lesson.CanCheck) Tick(lesson.Id, !lesson.IsDone);
    }

    /// <summary>The box says what the engine saved; a tick that it could not save is said when TICKS says so (#918 P2-1).</summary>
    private void Tick(string lesson, bool done)
    {
        var click = _ticks.Click(lesson, done ? TickKind.Done : TickKind.NotDone, Read<TicksModel>(), () => engine() is { } live && live.SetLessonDone(lesson, done, leavesWatchlist: false) == Status.Ok);
        if (click != TickClick.Ignored) Say(click == TickClick.Refused ? builder[NotSaved] : null);
    }

    public void Watch()
    {
        if (Shown is { CanWatch: true } page) Ask(NotWatched, live => live.SetLessonWatchlisted(_id, _course, !page.InWatchlist));
    }

    private void Ask(string refused, Func<Engine, int> command)
    {
        _ticks.ClearError();
        Say(engine() is { } live && command(live) == Status.Ok ? null : builder[refused]);
    }

    private void Say(string? problem)
    {
        _problem = problem;
        Refresh();
    }

    /// <summary>Its page on Webex, in the browser or on the clipboard.</summary>
    public void Link(bool copies)
    {
        if (Shown?.CanLink != true) return;
        Say(null);
        host.Links?.Ask(_id, copies, problem =>
        {
            Say(problem);
            if (copies && problem is null) Copied?.Invoke();
        });
    }

    // ----- The files: only to read, what changes them is on the page of the course -----

    bool? IFilePreviews.CanEdit => null;
    public IReadOnlyList<CourseFileRow> Previews() => Shown?.Files.ToArray() ?? [];
    public string? Find(CourseFileRow file) => CourseFiles.Find(_source.Settings?.RootPath, _source.Course?.Course.Folder, file.Path);
    public void OpenFile(CourseFileRow file) => Show(file, CourseFiles.Opens(file.Path));
    public void Reveal(CourseFileRow file) => Show(file, false);

    private void Show(CourseFileRow file, bool open)
    {
        if (Find(file) is { } path) host.ShowFile(path, open);
    }

    // ----- What is shown -----

    private void Tick()
    {
        bool searches = _source.Playback?.Phase is PlaybackPlaybackPhase.Opening or PlaybackPlaybackPhase.Recovering || _source is { IsAsked: true, Playback: null };
        double duration = player.Duration > 0 && _stream != 0 ? player.Duration : _source.Playback?.Duration ?? 0;
        var clock = new LectureClock(_stream != 0 && !_isThere ? _startAt : _position, duration, _isPlaying, searches || _stream != 0 && !_isOpen || _isWaiting, _isOpen && duration > 0, Speed, player.IsMuted);
        if (clock == Clock && !_isNew) return;
        _isNew = false;
        _tick?.Invoke(Clock = clock);
    }

    private void Refresh()
    {
        var page = builder.Build(_source, _id, _problem);
        if (page != Shown) _draw?.Invoke(Shown = page);
        _ticks.Drawn(_since); // a click is answered only against the page that is on screen
        Tick();
    }

    private PlaybackPlayback? Mine(PlaybackPlayback? playback) => playback?.LessonId == _id ? playback : null;

    private void ReadAll(int refused, bool isAsked = false)
    {
        // TICKS first: what is read after it is never older than the outcomes it brings.
        var ticks = Read<TicksModel>();
        _source = new(_course == 0 ? null : Read<CourseModel>(_course), Read<WatchlistModel>(), Read<SettingsModel>(), Mine(Read<PlaybackModel>()?.Playback), refused, isAsked);
        _since = ticks?.Since ?? _since;
        var before = _ticks.Error;
        _ticks.Read(ticks, _ => null);
        if (_ticks.Error is not null && _ticks.Error != before) _problem = builder[NotSaved];
    }

    private T? Read<T>(long argument = 0) where T : class, IReadModel
    {
        try { return engine()?.Read<T>(argument, out var model) == Status.Ok ? model : null; }
        catch (JsonException error) { Debug.WriteLine(error); return null; }
    }

    private static void Stop(ref ITimer? timer)
    {
        timer?.Dispose();
        timer = null;
    }
}
