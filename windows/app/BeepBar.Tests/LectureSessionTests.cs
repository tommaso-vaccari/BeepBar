using System.Globalization;
using System.Text.Json.Nodes;
using System.Xml.Linq;
using BeepBar.App;
using BeepBar.Core.Interop;
using Microsoft.Extensions.Time.Testing;

namespace BeepBar.Tests;

/// <summary>The page of a lecture: what it says, what the player is told and what the engine hears of it.</summary>
public sealed class LectureSessionTests : IDisposable
{
    private sealed class FakePlayer : ILecturePlayer
    {
        public event Action<LectureSignal>? Signalled;
        public event Action<PlaybackFailure>? Failed;
        public readonly List<string> Did = [];
        public double Position { get; set; }
        public double Duration { get; set; }
        public bool IsMuted { get; set; }
        public double Fastest = 4;
        public bool Supports(double speed) => speed <= Fastest;
        public void Load(Uri stream, double startAt, double speed, bool plays, bool shows, string title, string course) =>
            Did.Add(FormattableString.Invariant($"load {stream.AbsolutePath} {startAt} {speed} {(plays ? "plays" : "waits")} {title} {course}"));
        public void Play() => Did.Add("play");
        public void Pause() => Did.Add("pause");
        public void Seek(double position) { Position = position; Did.Add(FormattableString.Invariant($"seek {position}")); }
        public void SetSpeed(double speed) => Did.Add(FormattableString.Invariant($"speed {speed}"));
        public void Unload() => Did.Add("unload");
        public void Say(LectureSignal signal, double? at = null) { Position = at ?? Position; Signalled?.Invoke(signal); }
        public void Break(PlaybackFailure cause) => Failed?.Invoke(cause);
    }

    private static readonly Dictionary<string, string> Texts =
        XDocument.Load(Path.Combine(AppContext.BaseDirectory, "Resources.it.resw")).Root!.Elements("data")
            .ToDictionary(data => (string)data.Attribute("name")!, data => data.Element("value")!.Value);

    private readonly Dictionary<(int Model, long Argument), string> _documents = Documents();
    private readonly List<LecturePage> _drawn = [];
    private readonly List<LectureClock> _ticks = [];
    private readonly List<ShellPage> _went = [];
    private readonly List<string> _asked = [], _browsed = [], _copied = [], _listed = [];
    private readonly List<(string, bool)> _files = [];
    private readonly LessonLinks _links;
    private readonly FakePlayer _player = new() { Duration = 5760 };
    private readonly FakeTimeProvider _time = new();
    private readonly FakeDispatcher _ui = new();
    private readonly Engine _engine;
    private readonly LectureSession _session;
    private PlayerPreferences _chosen = new(1.5);
    private int _answer = Status.Ok;
    private string _audio = "off";

    public LectureSessionTests()
    {
        _engine = Engine.Create(new FixtureNative(_documents)
        {
            Folders = (name, arguments) => { (name == "CourseShowFiles" ? _listed : _asked).Add(string.Create(CultureInfo.InvariantCulture, $"{name} {string.Join(' ', arguments.Select(each => Convert.ToString(each, CultureInfo.InvariantCulture)))}").TrimEnd()); return _answer; },
        }, _ui, new ParityClock(), "{}", out _)!;
        var text = new EngineText(key => Texts[key], CultureInfo.GetCultureInfo("it-IT"), new ParityClock());
        _links = new LessonLinks(() => _engine, text, _browsed.Add, _copied.Add);
        _session = new LectureSession(() => _engine, new LectureBuilder(text), _player,
            new LectureHost { Go = _went.Add, OpenBrowser = _browsed.Add, ShowFile = (file, open) => _files.Add((file, open)), Links = _links, Read = () => _chosen, Save = chosen => _chosen = chosen }, _time, _ui);
    }

    public void Dispose() => _engine.Dispose();

    private static Dictionary<(int, long), string> Documents()
    {
        using var json = typeof(LectureSessionTests).Assembly.GetManifestResourceStream("BeepBar.Harness.Fixtures.json")!;
        return new ParityFixtures(json).Documents("WinLecture");
    }

    private LecturePage Shown => _drawn[^1];
    private void Open(string id = "l101-15", long course = 101) => _session.Open(id, course, _drawn.Add, _ticks.Add);

    private void Edit(int model, long argument, Action<JsonNode> change)
    {
        var document = JsonNode.Parse(_documents[(model, argument)])!;
        change(document);
        _documents[(model, argument)] = document.ToJsonString();
    }

    private void Playback(string? phase, int stream = 1, double? startAt = 3571, string? problem = null, string? browser = null, bool keepsPlace = false, string audio = "original")
    {
        Edit(Model.Playback, 0, model => model["playback"] = phase is null ? null : new JsonObject
        {
            ["streamId"] = stream, ["lessonId"] = "l101-15", ["courseId"] = 101, ["title"] = "Gradient descent and momentum", ["phase"] = phase,
            ["streamUrl"] = phase == "ready" ? $"https://stream.example.invalid/{stream}.m3u8" : null, ["startAt"] = startAt, ["duration"] = 5760, ["browserUrl"] = browser, ["problem"] = problem, ["keepsPlace"] = keepsPlace, ["audio"] = audio, ["fileIds"] = new JsonArray("l15", "gone"),
        });
        _session.Published(EngineEventKind.Recordings);
    }

    private void Access(string access, string? problem = null)
    {
        Edit(Model.Settings, 0, model => model["recordings"] = new JsonObject { ["isEnabled"] = true, ["access"] = access, ["signInProblem"] = problem, ["enhancedAudio"] = new JsonObject { ["choice"] = _audio, ["kinds"] = new JsonArray("levelled") }, ["email"] = null, ["sessionExpiresAt"] = null, ["canForgetStudyData"] = false, ["studyDeletionFailed"] = false, ["sessionDeletionFailed"] = false });
        _session.Published(EngineEventKind.Settings);
    }

    /// <summary>The lecture plays from the place where it was left.</summary>
    private void OpenAndPlay()
    {
        Open();
        _player.Say(LectureSignal.Opened, 0);
        _player.Say(LectureSignal.Playing, 3571);
        _asked.Clear();
        _player.Did.Clear();
    }

    private void Link(string? id, string? url = null, string? problem = null)
    {
        Edit(Model.Playback, 0, model =>
        {
            model["generation"] = (int)model["generation"]! + 1;
            model["link"] = id is null ? null : new JsonObject { ["lessonId"] = id, ["url"] = url, ["problem"] = problem };
        });
        _links.Published(EngineEventKind.Recordings);
        _session.Published(EngineEventKind.Recordings);
    }

    // ----- What reviews and the Mac ask for -----

    [Fact]
    public void Until_the_engine_answers_the_page_waits_and_does_not_say_that_it_stopped()
    {
        Edit(Model.Playback, 0, model => model["playback"] = null);
        Open();
        Assert.Null(Shown.Notice);
        Assert.True(_ticks[^1].IsLoading);
        _session.Published(EngineEventKind.Courses);
        Assert.Null(Shown.Notice);
        _session.Published(EngineEventKind.Recordings);
        Assert.Equal(LectureAction.Play, Shown.Notice!.Action);
        Assert.False(_ticks[^1].IsLoading);
    }

    [Fact]
    public void A_lecture_opened_by_an_agent_is_shown_where_the_agent_said_and_not_opened_again()
    {
        Playback("opening", stream: 7, startAt: 60);
        Assert.Equal(ShellPage.Lesson("l101-15", 101), _session.TakeAsked());
        Playback("ready", stream: 8, startAt: 60); // found before the window is there
        Open();
        Assert.DoesNotContain(_asked, each => each.StartsWith("PlaybackOpen", StringComparison.Ordinal));
        Assert.StartsWith("load /8.m3u8 60 1.5 plays", _player.Did[^1], StringComparison.Ordinal);
        // The next page the student opens asks for its own.
        _session.Close();
        Open();
        Assert.Contains(_asked, each => each.StartsWith("PlaybackOpen", StringComparison.Ordinal));
    }

    [Fact]
    public void An_agent_that_opens_the_lecture_already_on_the_page_makes_it_play_again()
    {
        OpenAndPlay();
        _player.Say(LectureSignal.Paused, 3600);
        Playback("ready", stream: 8, startAt: 60);
        Assert.StartsWith("load /8.m3u8 60 1.5 waits", _player.Did[^1], StringComparison.Ordinal);
        Assert.Equal(ShellPage.Lesson("l101-15", 101), _session.TakeAsked());
        Assert.Equal("play", _player.Did[^1]);
        // Asked before the page has heard of the new stream.
        _player.Say(LectureSignal.Playing, 60);
        _player.Say(LectureSignal.Paused, 70);
        _player.Did.Clear();
        Edit(Model.Playback, 0, model => (model["playback"]!["streamId"], model["playback"]!["streamUrl"], model["playback"]!["startAt"]) = (9, "https://stream.example.invalid/9.m3u8", 90));
        _session.TakeAsked();
        Assert.StartsWith("load /9.m3u8 90 1.5", _player.Did.First(each => each != "unload"), StringComparison.Ordinal);
        Assert.Equal("play", _player.Did[^1]);
        Assert.DoesNotContain(_asked, each => each.StartsWith("PlaybackOpen", StringComparison.Ordinal));
        Playback(null);
        Assert.Null(_session.TakeAsked());
    }

    [Fact]
    public void A_pause_that_the_player_has_not_confirmed_is_not_an_old_one()
    {
        OpenAndPlay();
        _time.Advance(TimeSpan.FromHours(1));
        _session.PlayOrPause();
        _session.PlayOrPause();
        Assert.Equal(["pause", "play"], _player.Did);
        Assert.Empty(_asked);
    }

    [Fact]
    public void The_files_of_the_lesson_are_those_the_engine_says_and_can_only_be_read()
    {
        Open();
        Assert.Equal(["CourseShowFiles 101"], _listed);
        Assert.Equal(["Lecture 15 - Gradient descent.pdf", "Lab 06 - Gradient descent.ipynb", "Appunti L15.md"], Shown.Files.Select(file => file.Name));
        Assert.Equal(Shown.Files, _session.Previews());
        Assert.Null(((IFilePreviews)_session).CanEdit);
        Playback("ready");
        Assert.Equal(["l15"], Shown.Files.Select(file => file.Id));
        Playback(null);
        Assert.Empty(Shown.Files);
        _session.Close();
        Assert.Equal(["CourseShowFiles 101", "CourseShowFiles 0"], _listed);
    }

    [Fact]
    public void The_link_is_copied_or_opened_when_the_engine_has_found_it()
    {
        int copied = 0;
        _session.Copied += () => copied++;
        OpenAndPlay();
        _session.Link(copies: true);
        Assert.Equal("RecordingsFindLink l101-15", Assert.Single(_asked));
        Link("l101-15");
        Link("l101-16", "https://webex.example.invalid/16");
        Assert.Empty(_copied);
        Link("l101-15", "https://webex.example.invalid/15");
        Link("l101-15", "https://webex.example.invalid/15");
        Assert.Equal(("https://webex.example.invalid/15", 1), (Assert.Single(_copied), copied));
        _session.Link(copies: false);
        Link("l101-15", "https://webex.example.invalid/15");
        Assert.Equal("https://webex.example.invalid/15", Assert.Single(_browsed));
        Assert.Equal(1, copied);
    }

    [Fact]
    public void A_link_that_cannot_be_had_says_why()
    {
        OpenAndPlay();
        _session.Link(copies: true);
        Link("l101-15", problem: "Il Politecnico non risponde.");
        Assert.Equal("Il Politecnico non risponde.", Shown.Problem);
        _session.Link(copies: false);
        Assert.Null(Shown.Problem);
        Link("l101-15", "file:///C:/Windows/System32/calc.exe");
        Assert.Equal("Operazione non riuscita. Riprova.", Shown.Problem);
        _answer = Status.Busy;
        _session.Link(copies: false);
        Assert.Equal(Texts["NewsBusy"], Shown.Problem);
        Assert.Empty(_copied.Concat(_browsed));
        Access("needsSignIn");
        _asked.Clear();
        Assert.False(Shown.CanLink);
        _session.Link(copies: false);
        Assert.Empty(_asked);
    }

    [Fact]
    public void An_answer_to_an_earlier_click_and_a_second_click_change_nothing()
    {
        OpenAndPlay();
        _session.Link(copies: false);
        Link("l101-15", problem: "Il Politecnico non risponde.");
        _session.Link(copies: false);
        _session.Link(copies: false);
        Assert.Equal(2, _asked.Count(call => call == "RecordingsFindLink l101-15"));
        _links.Published(EngineEventKind.Recordings); // something else of the recordings, with the old problem still there
        Assert.Null(Shown.Problem);
        Link("l101-15", "https://webex.example.invalid/15");
        Assert.Single(_browsed);
    }

    [Fact]
    public void A_search_that_the_engine_let_go_is_asked_again()
    {
        OpenAndPlay();
        _session.Link(copies: true);
        Link("l101-15");
        Link(null); // another lecture started
        _session.Link(copies: true);
        Assert.Equal(2, _asked.Count(call => call == "RecordingsFindLink l101-15"));
        Link("l101-15", "https://webex.example.invalid/15");
        Assert.Single(_copied);
    }

    [Fact]
    public void Files_that_were_dropped_with_their_folder_are_asked_again()
    {
        Open();
        _listed.Clear();
        Edit(Model.Course, 101, model => model["materials"] = new JsonObject { ["isLoaded"] = false, ["isLoading"] = false, ["isBusy"] = false, ["problem"] = null, ["undo"] = null, ["excludedUpdates"] = new JsonArray() });
        _session.Published(EngineEventKind.Courses);
        Assert.Equal(["CourseShowFiles 101"], _listed);
    }

    [Fact]
    public void The_link_still_opens_after_the_page_is_closed_but_nobody_is_told()
    {
        OpenAndPlay();
        _session.Link(copies: false);
        _session.Close();
        int drawn = _drawn.Count;
        Link("l101-15", "https://webex.example.invalid/15");
        Assert.Single(_browsed);
        Assert.Equal(drawn, _drawn.Count);
    }

    // ----- What it says -----

    [Fact]
    public void The_page_says_what_the_board_says()
    {
        Open();
        Assert.Equal(("NAML › Lezione 15", "gio 29 ott", "Lezione 15 · Gradient descent and momentum", "NAML", "gio 29 ott · 1 h 36 · 36 min rimasti"),
            (Shown.Title, Shown.Day, Shown.Name, Shown.Course, Shown.Meta));
        Assert.Equal((false, true, null, "NAML · 10 da guardare"), (Shown.IsDone, Shown.CanCheck, Shown.Notice, Shown.UpcomingNote));
        Assert.Equal(["l101-16", "l101-17", "l101-18", "l101-19", "l101-20", "l101-21", "l101-22", "l101-23", "l101-24"], Shown.Upcoming.Select(row => row.Id));
        Assert.Equal(("16 · Adam and adaptive methods", "Lezione 16 · Adam and adaptive methods", "mar 3 nov", "1 h 37"), (Shown.Next!.Title, Shown.Next.Name, Shown.Next.Detail, Shown.Next.Amount));
        Assert.Equal(("Nuova · mar 1 dic", true), (Shown.Upcoming[^1].Detail, Shown.Upcoming[^1].IsNew));
    }

    [Fact]
    public void The_last_lesson_has_nothing_after_it()
    {
        Open("l101-24");
        Assert.Empty(Shown.Upcoming);
        Assert.Null(Shown.Next);
        _session.Next();
        Assert.Empty(_went);
    }

    [Fact]
    public void A_lesson_added_by_its_link_needs_no_course()
    {
        Edit(Model.Watchlist, 0, model => model["lessons"] = new JsonArray(new JsonObject
        {
            ["lesson"] = new JsonObject
            {
                ["id"] = "webex-1", ["courseId"] = 0, ["number"] = null, ["title"] = "Seminario", ["kind"] = "", ["date"] = "2026-11-28T09:00:00Z", ["minutes"] = 72, ["fraction"] = 0,
                ["isDone"] = false, ["isNew"] = false, ["checkboxVisible"] = true, ["checkboxEnabled"] = true, ["inWatchlist"] = true, ["isAdded"] = true, ["progress"] = null,
            },
            ["courseId"] = null, ["courseName"] = "", ["group"] = "added", ["addedAt"] = null, ["isUnavailable"] = false, ["canLeave"] = false,
        }));
        Open("webex-1", 0);
        Assert.Equal(("Seminario", "Seminario", "sab 28 nov · 1 h 12 · Da guardare", false), (Shown.Title, Shown.Name, Shown.Meta, Shown.CanWatch));
        Assert.Equal("PlaybackOpen webex-1 0", _asked[0]);
    }

    [Theory]
    [InlineData(0, "0:00")]
    [InlineData(59.9, "0:59")]
    [InlineData(3571, "59:31")]
    [InlineData(5760, "1:36:00")]
    public void Time_is_short(double seconds, string says) => Assert.Equal(says, LectureClock.Time(seconds));

    // ----- The stream -----

    [Fact]
    public void The_player_gets_the_stream_and_the_place()
    {
        Playback("opening", startAt: null);
        Open();
        Assert.Equal("PlaybackOpen l101-15 101", Assert.Single(_asked));
        Assert.Empty(_player.Did);
        Assert.True(_session.Clock.IsLoading);
        Playback("ready", stream: 2);
        Assert.Equal("load /2.m3u8 3571 1.5 plays Lezione 15 · Gradient descent and momentum NAML", Assert.Single(_player.Did));
        Assert.Equal((3571, 5760), (_session.Clock.Position, _session.Clock.Duration)); // before the player is there
        _session.Published(EngineEventKind.Recordings);
        Assert.Single(_player.Did); // the same stream is not loaded again
    }

    [Fact]
    public void The_place_is_kept_until_the_player_is_there()
    {
        Open();
        _asked.Clear();
        _player.Say(LectureSignal.Playing, 0);
        Assert.Equal("PlaybackReport 1 0 -1 5760", Assert.Single(_asked));
        Assert.Equal(3571, _session.Clock.Position);
        _time.Advance(LectureSession.ReportInterval);
        _player.Say(LectureSignal.Ticked, 3572);
        Assert.Equal("PlaybackReport 1 0 3572 5760", _asked[^1]);
    }

    [Fact]
    public void The_engine_hears_where_it_is_every_few_seconds()
    {
        OpenAndPlay();
        _player.Say(LectureSignal.Ticked, 3572);
        Assert.Empty(_asked);
        Assert.Equal(3572, _ticks[^1].Position);
        _time.Advance(LectureSession.ReportInterval);
        _player.Say(LectureSignal.Ticked, 3577);
        Assert.Equal("PlaybackReport 1 0 3577 5760", Assert.Single(_asked));
        _player.Say(LectureSignal.Paused, 3578);
        Assert.Equal("PlaybackReport 1 1 3578 5760", _asked[^1]);
    }

    [Fact]
    public void Leaving_the_page_ends_the_lecture()
    {
        OpenAndPlay();
        _player.Say(LectureSignal.Ticked, 3600);
        _session.Close();
        Assert.Equal("PlaybackReport 1 2 3600 5760", Assert.Single(_asked));
        Assert.Equal("unload", Assert.Single(_player.Did));
        _player.Say(LectureSignal.Playing); // late
        _session.Close();
        Assert.Single(_asked);
    }

    [Fact]
    public void Leaving_before_the_stream_comes_ends_the_search()
    {
        Playback("opening", startAt: null);
        Open();
        _asked.Clear();
        _session.Close();
        Assert.Equal("PlaybackReport 1 2 -1 5760", Assert.Single(_asked));
        Assert.Equal("unload", Assert.Single(_player.Did)); // it is ready before the stream is
    }

    [Fact]
    public void A_stream_that_breaks_goes_on_with_a_fresh_one()
    {
        OpenAndPlay();
        _player.Say(LectureSignal.Ticked, 3700);
        _player.Break(PlaybackFailure.Recoverable);
        Assert.Equal("PlaybackFailed 1 1 3700", Assert.Single(_asked));
        Playback("recovering");
        Assert.True(_session.Clock.IsLoading);
        Assert.Empty(_player.Did); // the picture stays where it stopped
        Playback("ready", stream: 2, startAt: 3700);
        Assert.StartsWith("load /2.m3u8 3700 1.5 plays", Assert.Single(_player.Did));
        _asked.Clear();
        _player.Say(LectureSignal.Paused, 0); // what a player says while it opens
        Assert.Empty(_asked);
        _player.Break(PlaybackFailure.Recoverable);
        Assert.Equal("PlaybackFailed 2 1 3700", Assert.Single(_asked)); // not the 0 where the new player stands
    }

    [Fact]
    public void Another_audio_goes_on_where_the_player_is()
    {
        OpenAndPlay();
        _player.Say(LectureSignal.Ticked, 3700);
        _player.Position = 3700.4; // between two ticks
        Playback("ready", stream: 2, startAt: 3695, keepsPlace: true, audio: "enhanced");
        Assert.StartsWith("load /2.m3u8 3700.4 1.5 plays", Assert.Single(_player.Did));
        _player.Did.Clear();
        _player.Position = 0; // the new one opens
        Playback("ready", stream: 3, startAt: 3695, keepsPlace: true);
        Assert.StartsWith("load /3.m3u8 3700.4 1.5 plays", Assert.Single(_player.Did));
        _player.Say(LectureSignal.Playing, 3701);
        _session.PlayOrPause();
        _player.Say(LectureSignal.Paused, 3702);
        _player.Did.Clear();
        Playback("ready", stream: 4, startAt: 3702, keepsPlace: true, audio: "enhanced");
        Assert.StartsWith("load /4.m3u8 3702 1.5 waits", Assert.Single(_player.Did));
    }

    [Fact]
    public void An_audio_that_breaks_off_gives_the_lecture_back_where_it_was()
    {
        OpenAndPlay();
        _player.Say(LectureSignal.Ticked, 3700);
        _player.Position = 0; // what a player that gave up can say
        _player.Break(PlaybackFailure.Recoverable);
        Playback("ready", stream: 2, startAt: 3700, keepsPlace: true, audio: "failed");
        Assert.StartsWith("load /2.m3u8 3700 1.5 plays", Assert.Single(_player.Did));
    }

    [Fact]
    public void The_audio_is_chosen_by_the_engine_and_says_when_it_does_not_work()
    {
        OpenAndPlay();
        Access("ready");
        Assert.Equal(new LectureAudio(AudioKind.Off, new([AudioKind.Levelled])), Shown.Audio);
        _asked.Clear();
        _session.SetAudio(AudioKind.Levelled);
        Assert.Equal("PlaybackSetAudio 1", Assert.Single(_asked));
        _audio = "levelled";
        Access("ready");
        Playback("ready", audio: "failed");
        Assert.Equal(AudioKind.Levelled, Shown.Audio!.Choice);
        Assert.Equal(Texts["enhanced_audio_didn_t_work_for_this_lecture_you_3bc822"], Shown.Problem);
        _answer = Status.Unsupported;
        _session.SetAudio(AudioKind.Off);
        Assert.Equal(Texts["operation_failed_try_again_d9a59d"], Shown.Problem);
    }

    [Fact]
    public void A_paused_lecture_does_not_start_by_itself()
    {
        OpenAndPlay();
        _session.PlayOrPause();
        _player.Say(LectureSignal.Paused, 3700);
        _player.Break(PlaybackFailure.Recoverable);
        _player.Did.Clear();
        Playback("ready", stream: 2, startAt: 3700);
        Assert.Contains(" waits ", Assert.Single(_player.Did));
    }

    [Fact]
    public void It_can_be_paused_while_it_opens()
    {
        Playback("opening", startAt: null);
        Open();
        _session.PlayOrPause();
        Playback("ready");
        Assert.Contains(" waits ", Assert.Single(_player.Did));
        _session.PlayOrPause();
        Assert.Equal("play", _player.Did[^1]);
    }

    [Fact]
    public void A_stream_that_never_played_has_no_place()
    {
        Playback("ready", startAt: null);
        Open();
        _asked.Clear();
        _player.Break(PlaybackFailure.Unknown);
        Assert.Equal("PlaybackFailed 1 0 -1", Assert.Single(_asked));
    }

    [Fact]
    public void Waiting_too_long_is_a_dead_stream()
    {
        OpenAndPlay();
        _player.Say(LectureSignal.Waiting, 3580);
        _player.Say(LectureSignal.Playing, 3580);
        _time.Advance(LectureSession.StallThreshold);
        _ui.Pump();
        Assert.DoesNotContain(_asked, each => each.StartsWith("PlaybackFailed", StringComparison.Ordinal));
        _player.Say(LectureSignal.Waiting, 3590);
        Assert.True(_session.Clock.IsLoading);
        _time.Advance(LectureSession.StallThreshold);
        _ui.Pump();
        Assert.Equal("PlaybackFailed 1 1 3590", _asked[^1]);
    }

    private bool Reported => _asked.Any(each => each.StartsWith("PlaybackFailed", StringComparison.Ordinal));

    private void Wait(TimeSpan time)
    {
        _time.Advance(time);
        _ui.Pump();
    }

    /// <summary>The player has the stream and says nothing more: it never shows a picture.</summary>
    private void OpenAndLoad()
    {
        Playback("ready");
        Open();
        _asked.Clear();
    }

    [Fact]
    public void A_stream_that_never_starts_is_a_dead_one() // #918 P2-4
    {
        OpenAndLoad();
        _player.Say(LectureSignal.Paused, 0); // the player stands still while it opens: nobody paused it
        _player.Say(LectureSignal.Waiting, 0);
        Wait(LectureSession.StartThreshold - TimeSpan.FromSeconds(1));
        Assert.False(Reported);
        Wait(TimeSpan.FromSeconds(1));
        Assert.Equal("PlaybackFailed 1 1 -1", Assert.Single(_asked));
        Wait(LectureSession.StartThreshold);
        Assert.Single(_asked);
    }

    [Fact]
    public void A_stream_that_opened_and_shows_nothing_gets_a_new_address_also_at_the_beginning()
    {
        Playback("ready", startAt: null);
        Open();
        _asked.Clear();
        _player.Say(LectureSignal.Opened, 0);
        Wait(LectureSession.StartThreshold);
        Assert.Equal("PlaybackFailed 1 1 0", Assert.Single(_asked)); // without a place the engine opens the browser
    }

    [Fact]
    public void A_stream_that_starts_in_time_is_left_alone()
    {
        OpenAndLoad();
        _player.Say(LectureSignal.Opened, 0);
        Wait(LectureSession.StartThreshold - TimeSpan.FromSeconds(1));
        _player.Say(LectureSignal.Playing, 3571);
        Wait(LectureSession.StartThreshold);
        Assert.False(Reported);
    }

    [Fact]
    public void A_lecture_paused_while_it_opens_waits_again_only_from_the_next_play()
    {
        OpenAndLoad();
        _session.PlayOrPause();
        Wait(LectureSession.StartThreshold);
        Assert.False(Reported);
        _session.PlayOrPause();
        Wait(LectureSession.StartThreshold - TimeSpan.FromSeconds(1));
        Assert.False(Reported);
        Wait(TimeSpan.FromSeconds(1));
        Assert.True(Reported);
    }

    [Fact]
    public void The_play_button_of_windows_asks_as_the_one_of_the_page()
    {
        OpenAndPlay();
        _player.Say(LectureSignal.PlayAsked);
        Assert.Empty(_player.Did); // it plays already
        _player.Say(LectureSignal.Paused, 3600);
        _player.Say(LectureSignal.PlayAsked);
        Assert.Equal("play", Assert.Single(_player.Did));
        _player.Say(LectureSignal.Playing);
        _player.Say(LectureSignal.Paused, 3700);
        _time.Advance(LectureSession.StaleAfterPause);
        _asked.Clear();
        _player.Say(LectureSignal.PlayAsked);
        Assert.Equal("PlaybackFailed 1 3 3700", Assert.Single(_asked));
    }

    [Fact]
    public void After_a_long_pause_the_address_is_old()
    {
        OpenAndPlay();
        _player.Say(LectureSignal.Paused, 3600);
        _asked.Clear();
        _session.PlayOrPause();
        Assert.Equal("play", _player.Did[^1]);
        _player.Say(LectureSignal.Playing);
        _player.Say(LectureSignal.Paused, 3700);
        _time.Advance(LectureSession.StaleAfterPause);
        _asked.Clear();
        _player.Did.Clear();
        _session.PlayOrPause();
        Assert.Equal("PlaybackFailed 1 3 3700", Assert.Single(_asked));
        Assert.Empty(_player.Did);
        Playback("ready", stream: 2, startAt: 3700);
        Assert.Contains(" plays ", Assert.Single(_player.Did));
    }

    [Fact]
    public void Signing_out_takes_the_lecture_away()
    {
        OpenAndPlay();
        Playback(null);
        Assert.Equal("unload", Assert.Single(_player.Did));
        Assert.Equal(new LectureNotice("La riproduzione è ferma.", "Riproduci", LectureAction.Play), Shown.Notice);
        _session.Act();
        Assert.Equal("PlaybackOpen l101-15 101", _asked[^1]);
    }

    // ----- What goes wrong -----

    [Fact]
    public void Without_a_sign_in_it_asks_for_one_and_then_plays()
    {
        Access("needsSignIn");
        Playback(null);
        _answer = Status.State;
        Open();
        Assert.Equal(new LectureNotice("Accedi con Polimi per riprodurre questa lezione.", "Accedi con Polimi", LectureAction.SignIn), Shown.Notice);
        _answer = Status.Ok;
        _session.Act();
        Assert.Equal("RecordingsSignIn", _asked[^1]);
        Access("signingIn");
        Assert.Equal((true, null), (Shown.Notice!.IsBusy, Shown.Notice.Button));
        Access("needsSignIn", "Il Politecnico non risponde.");
        Assert.Equal("Il Politecnico non risponde.", Shown.Notice.Text);
        _asked.Clear();
        Access("ready");
        Assert.Equal("PlaybackOpen l101-15 101", Assert.Single(_asked));
    }

    [Fact]
    public void A_sign_in_that_is_over_is_asked_for_by_trying_again()
    {
        OpenAndPlay();
        Playback("stopped", problem: "Accedi di nuovo con Polimi.");
        Access("needsSignIn");
        Assert.Equal(("Riprova", 3571), (Shown.Notice!.Button, _ticks[^1].Position)); // a lesson from a link plays without one
        Assert.Equal("unload", _player.Did[^1]); // what is left of it would keep the screen on
        _answer = Status.State;
        _asked.Clear();
        _session.Act();
        Assert.Equal(["PlaybackOpen l101-15 101", "RecordingsSignIn"], _asked);
        Assert.Equal("Accedi con Polimi", Shown.Notice!.Button);
        _answer = Status.Ok;
        Access("signingIn");
        Assert.True(Shown.Notice!.IsBusy);
        _asked.Clear();
        Access("ready");
        Assert.Equal("PlaybackOpen l101-15 101", Assert.Single(_asked));
    }

    [Fact]
    public void Each_page_hears_where_the_player_is()
    {
        Playback("opening", startAt: null);
        Open();
        _ticks.Clear();
        _session.Close();
        Open(); // it stands where the one before did
        Assert.Single(_ticks);
    }

    [Fact]
    public void A_skip_before_the_player_is_there_starts_from_the_place_that_was_kept()
    {
        Open();
        _player.Say(LectureSignal.Opened, 0);
        _player.Did.Clear();
        _session.Skip(PlayerPreferences.SkipSeconds);
        Assert.Equal("seek 3581", Assert.Single(_player.Did));
    }

    [Fact]
    public void While_a_fresh_stream_is_on_its_way_nothing_can_be_sought()
    {
        OpenAndPlay();
        _player.Break(PlaybackFailure.Recoverable);
        Playback("recovering");
        Assert.False(_ticks[^1].CanSeek);
        _session.Seek(100);
        Assert.Empty(_player.Did);
    }

    [Fact]
    public void A_speed_the_stream_does_not_have_becomes_the_nearest()
    {
        _chosen = new(4);
        _player.Fastest = 2;
        Open();
        _player.Did.Clear();
        _player.Say(LectureSignal.Opened, 0);
        Assert.Equal("speed 2", Assert.Single(_player.Did));
        Assert.Equal((2, 4), (_ticks[^1].Speed, _chosen.Speed)); // the next lecture may have it
        _session.Step(-1);
        Assert.Equal(1.75, _chosen.Speed);
    }

    [Fact]
    public void A_lecture_that_stopped_can_be_tried_again()
    {
        OpenAndPlay();
        Playback("stopped", problem: "Webex non risponde.");
        Assert.Equal(new LectureNotice("Webex non risponde.", "Riprova", LectureAction.Play), Shown.Notice);
        _session.Act();
        Assert.Equal("PlaybackOpen l101-15 101", _asked[^1]);
    }

    [Fact]
    public void What_only_webex_can_play_opens_in_the_browser()
    {
        OpenAndPlay();
        Playback("browser", problem: "Non si riproduce qui.", browser: "https://politecnicomilano.webex.com/x");
        Assert.Equal(new LectureNotice("Non si riproduce qui.", "Apri nel browser", LectureAction.Browser), Shown.Notice);
        Assert.Equal("unload", Assert.Single(_player.Did));
        _session.Act();
        Assert.Equal("https://politecnicomilano.webex.com/x", Assert.Single(_browsed));
    }

    [Fact]
    public void An_address_that_is_not_of_the_web_is_not_opened()
    {
        Edit(Model.Playback, 0, model => model["playback"]!["streamUrl"] = "file:///C:/Windows/win.ini");
        Open();
        Assert.Empty(_player.Did);
        Assert.StartsWith("PlaybackFailed 1 2", _asked[^1]);
    }

    // ----- The controls -----

    [Fact]
    public void Skips_stay_inside_the_lecture()
    {
        Open();
        _session.Skip(10); // nothing is open yet
        Assert.Single(_player.Did);
        OpenAndPlay();
        _session.Skip(-PlayerPreferences.SkipSeconds);
        _session.Seek(5755);
        _session.Skip(PlayerPreferences.SkipSeconds);
        _session.Seek(-3);
        Assert.Equal(["seek 3561", "seek 5755", "seek 5760", "seek 0"], _player.Did);
        Assert.Equal(["PlaybackReport 1 0 3561 5760", "PlaybackReport 1 0 5755 5760", "PlaybackReport 1 0 5760 5760", "PlaybackReport 1 0 0 5760"], _asked);
    }

    [Fact]
    public void A_place_chosen_before_the_old_one_is_reported()
    {
        Open();
        _player.Say(LectureSignal.Opened, 0);
        _session.Seek(100);
        _asked.Clear();
        _player.Say(LectureSignal.Playing, 100);
        Assert.Equal("PlaybackReport 1 0 100 5760", Assert.Single(_asked));
    }

    [Fact]
    public void Play_at_the_end_starts_again()
    {
        OpenAndPlay();
        _player.Say(LectureSignal.Ended, 5760);
        Assert.Equal("PlaybackReport 1 1 5760 5760", _asked[^1]);
        _session.PlayOrPause();
        Assert.Equal(["seek 0", "play"], _player.Did);
    }

    [Fact]
    public void The_speed_is_kept_for_the_next_lecture()
    {
        OpenAndPlay();
        _player.Fastest = 2;
        Assert.Equal(2, _session.Speeds.Last());
        _session.Step(1);
        Assert.Equal((1.75, 1.75), (_chosen.Speed, _ticks[^1].Speed));
        _session.SetSpeed(2);
        _session.Step(1); // the stream goes no faster
        _session.SetSpeed(7);
        Assert.Equal(2, _chosen.Speed);
        Assert.Equal(["speed 1.75", "speed 2"], _player.Did);
    }

    [Fact]
    public void The_buttons_ask_the_engine()
    {
        OpenAndPlay();
        bool wasIn = Shown.InWatchlist;
        _session.MarkDone();
        _session.Watch();
        _session.Tick(Shown.Next!);
        Assert.Equal(["RecordingsSetDone l101-15 True False", $"RecordingsSetWatchlisted l101-15 101 {!wasIn}", "RecordingsSetDone l101-16 True False"], _asked);
        Assert.Null(Shown.Problem);
        _session.MarkDone(); // still waiting for its outcome: nothing more is asked (#918)
        Assert.Equal(3, _asked.Count);
        HomeFixtures.Ticked(_documents, "l101-15");
        _session.Published(EngineEventKind.Recordings);
        _answer = Status.Busy;
        _session.MarkDone();
        Assert.Equal("Impossibile salvare lo stato della lezione. Riprova.", Shown.Problem);
        _session.Next();
        Assert.Equal(ShellPage.Lesson("l101-16", 101), Assert.Single(_went));
    }

    [Fact]
    public void A_tick_that_is_not_saved_says_so() // #918 P2-1
    {
        OpenAndPlay();
        _session.MarkDone();
        Assert.Null(Shown.Problem);
        HomeFixtures.Ticked(_documents, "l101-15", saved: false);
        _session.Published(EngineEventKind.Recordings);
        Assert.Equal("Impossibile salvare lo stato della lezione. Riprova.", Shown.Problem);
    }

    [Fact]
    public void The_sound_can_be_turned_off()
    {
        OpenAndPlay();
        _session.ToggleMute();
        Assert.True(_player.IsMuted && _ticks[^1].IsMuted);
    }
}
