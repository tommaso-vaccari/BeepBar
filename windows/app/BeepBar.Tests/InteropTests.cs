using System.Text.Json;
using System.Text.Json.Nodes;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;
using Microsoft.Extensions.Time.Testing;

namespace BeepBar.Tests;

public class InteropTests
{
    private readonly FakeBeepbarNative _native = new();
    private readonly FakeDispatcher _ui = new();
    private readonly FakeTimeProvider _time = new();

    private Engine NewEngine() =>
        Engine.Create(_native, _ui, _time, "{}", out int status) ?? throw new Xunit.Sdk.XunitException($"create failed {status}");

    [Fact]
    public void Abi_matching_version_is_compatible()
    {
        Assert.Equal(AbiCheckResult.Compatible, AbiCheck.Run(_native, out _));
    }

    [Theory]
    [InlineData(0u, 5u)]          // major 0 requires the exact value: a newer minor is refused
    [InlineData(0u, 1u)]          // and so is an older one
    [InlineData(0u, 0u)]
    [InlineData(1u, 1u)]          // different major
    public void Abi_mismatch_is_refused(uint major, uint minor)
    {
        _native.Version = (major << 16) | minor;
        Assert.Equal(AbiCheckResult.Mismatch, AbiCheck.Run(_native, out uint actual));
        Assert.Equal(_native.Version, actual);
    }

    [Fact]
    public void Abi_missing_dll_is_reported_not_thrown()
    {
        _native.CoreMissing = true;
        Assert.Equal(AbiCheckResult.CoreMissing, AbiCheck.Run(_native, out _));
    }

    [Fact]
    public void Create_failure_returns_null_with_status()
    {
        _native.CreateStatus = Status.Unsupported;
        Assert.Null(Engine.Create(_native, _ui, _time, "{}", out int status));
        Assert.Equal(Status.Unsupported, status);
    }

    [Fact]
    public void Event_is_handed_to_the_dispatcher_and_raised_there_with_latency()
    {
        using var engine = NewEngine();
        var seen = new List<EngineEvent>();
        engine.EventReceived += seen.Add;

        _native.Raise(EngineEventKind.Settings, 5);
        Assert.Empty(seen);              // nothing runs on the Core thread
        Assert.Equal(1, _ui.Pending);

        _time.Advance(TimeSpan.FromMilliseconds(7));
        _ui.Pump();

        var e = Assert.Single(seen);
        Assert.Equal(EngineEventKind.Settings, e.Kind);
        Assert.Equal(5UL, e.Generation);
        Assert.Equal(TimeSpan.FromMilliseconds(7), e.Latency);
    }

    [Fact]
    public void Page_commands_reach_the_ui_in_order_and_what_it_says_goes_back()
    {
        var engine = NewEngine();
        var seen = new List<(PageCommand, ulong, string?)>();
        Assert.Equal(Status.Ok, engine.HostPage((command, number, text) => seen.Add((command, number, text))));
        _native.Page(1, 1, null);
        _native.Page(2, 2, "https://aunica.polimi.it/à");
        Assert.Empty(seen); // nothing runs on the Core thread
        _ui.Pump();
        Assert.Equal([(PageCommand.Open, 1ul, null), (PageCommand.Load, 2ul, "https://aunica.polimi.it/à")], seen);

        Assert.True(engine.AskPage(PageQuestion.Navigation, 2, "https://a/", 1));
        _native.Decision = 0;
        Assert.False(engine.AskPage(PageQuestion.NewWindow, 2, "https://a/", 0));
        _native.Decision = Status.State;
        Assert.False(engine.AskPage(PageQuestion.ServerError, 2, null, 503)); // no answer is a no
        engine.ReportPage(PageEvent.LoadFinished, 2, 7, "https://a/", isLoading: false);
        engine.AnswerPage(3, null, null, isLoading: true);
        Assert.Equal(["page ask 1 https://a/ 1", "page ask 3 https://a/ 0", "page ask 2  503", "page event 3 command=2 navigation=7 https://a/ False", "page answer 3 null True"], _native.Signals);

        _native.Page(10, 4, null);
        engine.Dispose();
        _ui.Pump();
        Assert.Equal(2, seen.Count);
        Assert.False(engine.AskPage(PageQuestion.Navigation, 2, "https://a/", 1));
    }

    [Fact]
    public void An_enrolment_reaches_the_ui_and_the_answer_goes_back()
    {
        // As HostedEnrolment.swift writes it; "later" is what a newer Core could add.
        const string json = """{"courseId":"3","courseName":"Àlgebra «1»","id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","keyRequired":true,"onSite":false,"siteArea":"Politecnico di Milano","siteName":"WeBeep","teachers":["Ada"],"later":1}""";
        var engine = NewEngine();
        var seen = new List<EnrolmentRequest?>();
        var pages = new List<string>();
        Assert.Equal(Status.Ok, engine.HostEnrolment(seen.Add, page => { pages.Add(page); return page != "https://no/"; }));
        _native.Enrolment(json);
        _native.Enrolment(null);
        _native.Enrolment("{}"); // nothing that can be asked
        Assert.Empty(seen); // nothing runs on the Core thread
        _ui.Pump();
        Assert.Equal(3, seen.Count);
        Assert.Equal(("6F9619FF-8B86-D011-B42D-00C04FC964FF", "WeBeep", "Politecnico di Milano", "Àlgebra «1»", true, false), (seen[0]!.Id, seen[0]!.SiteName, seen[0]!.SiteArea, seen[0]!.CourseName, seen[0]!.KeyRequired, seen[0]!.OnSite));
        Assert.Equal(["Ada"], seen[0]!.Teachers);
        Assert.Null(seen[1]);
        Assert.Null(seen[2]);

        // The Core waits for this answer: it does not pass through the UI.
        Assert.Equal((1, 0, 0), (_native.OpenPage("https://a/"), _native.OpenPage("https://no/"), _native.OpenPage(null)));
        Assert.Equal(["https://a/", "https://no/"], pages);
        Assert.Equal(0, _ui.Pending);

        engine.AnswerEnrolment("a-1", true, "chiàve");
        engine.AnswerEnrolment("a-2", false, null);
        Assert.Equal(["enrolment a-1 True chiàve", "enrolment a-2 False null"], _native.Signals);

        _native.Enrolment(json);
        engine.Dispose();
        _ui.Pump();
        Assert.Equal(3, seen.Count);
        Assert.Equal(Status.State, engine.AnswerEnrolment("a-1", true, null));
    }

    [Fact]
    public void The_folder_of_the_agents_goes_to_the_core_and_null_is_the_default()
    {
        var engine = NewEngine();
        Assert.Equal(Status.Ok, engine.SetAgentDownloads(@"D:\Università"));
        engine.SetAgentDownloads(null);
        Assert.Equal([@"agent downloads D:\Università", "agent downloads null"], _native.Signals);
        engine.Dispose();
        Assert.Equal(Status.State, engine.SetAgentDownloads(null));
    }

    [Fact]
    public void What_goes_wrong_while_a_page_opens_stays_out_of_the_core()
    {
        using var engine = NewEngine();
        bool asked = false;
        engine.HostEnrolment(_ => { }, _ => { asked = true; throw new InvalidOperationException(); });
        Assert.Equal(0, _native.OpenPage("https://a/"));
        Assert.True(asked);
    }

    [Fact]
    public void Event_queued_before_dispose_is_dropped()
    {
        var engine = NewEngine();
        var seen = new List<EngineEvent>();
        engine.EventReceived += seen.Add;
        _native.Raise(EngineEventKind.Account, 1);
        engine.Dispose();
        _ui.Pump();
        Assert.Empty(seen);
    }

    [Fact]
    public void A_course_picture_is_copied_and_its_buffer_freed_once()
    {
        _native.Image = [1, 0, 2];
        using var engine = NewEngine();
        Assert.Equal(Status.Ok, engine.TakeCourseImage(101, out var picture));
        Assert.Equal([1, 0, 2], picture);
        Assert.Equal(1, _native.StringsFreed);
        _native.Image = null;
        Assert.Equal(Status.NotFound, engine.TakeCourseImage(101, out picture));
        Assert.Null(picture);
        Assert.Equal(1, _native.StringsFreed);
        engine.Dispose();
        Assert.Equal(Status.State, engine.TakeCourseImage(101, out _));
    }

    [Fact]
    public void Read_returns_json_and_frees_the_core_buffer_once()
    {
        _native.ModelJson = "{\"schemaVersion\":1}";
        using var engine = NewEngine();
        Assert.Equal(Status.Ok, engine.Read(Model.Settings, 0, out var json));
        Assert.Equal("{\"schemaVersion\":1}", json);
        Assert.Equal(1, _native.StringsAllocated);
        Assert.Equal(1, _native.StringsFreed);
    }

    [Fact]
    public void Read_error_returns_status_and_null()
    {
        _native.ReadStatus = Status.Unsupported;
        using var engine = NewEngine();
        Assert.Equal(Status.Unsupported, engine.Read(Model.Account, 0, out var json));
        Assert.Null(json);
        Assert.Equal(0, _native.StringsFreed);
    }

    [Fact]
    public void Typed_home_read_accepts_additive_fields_and_frees_the_buffer()
    {
        var fixture = JsonNode.Parse(ContractTests.Fixture("home", "Home"))!.AsObject();
        fixture["futureField"] = "visible only to newer clients";
        fixture["cards"]![0]!["futureCardField"] = true;
        _native.ModelJson = fixture.ToJsonString();
        using var engine = NewEngine();

        Assert.Equal(Status.Ok, engine.Read<HomeModel>(0, out var home));
        Assert.Equal((Model.Home, 0L), _native.LastRead);
        Assert.NotNull(home);
        Assert.Equal(7UL, home.Generation);
        Assert.NotEmpty(home.Cards);
        Assert.Equal(1, _native.StringsFreed);
    }

    [Fact]
    public void Typed_course_read_preserves_the_argument_and_core_status()
    {
        _native.ReadStatus = Status.Unsupported;
        using var engine = NewEngine();

        Assert.Equal(Status.Unsupported, engine.Read<CourseModel>(101L, out var course));
        Assert.Equal((Model.Course, 101L), _native.LastRead);
        Assert.Null(course);
        Assert.Equal(0, _native.StringsFreed);
    }

    [Fact]
    public void Typed_read_rejects_an_incompatible_schema_after_freeing_the_buffer()
    {
        var fixture = JsonNode.Parse(ContractTests.Fixture("home", "Home"))!.AsObject();
        fixture["schemaVersion"] = 2;
        _native.ModelJson = fixture.ToJsonString();
        using var engine = NewEngine();

        Assert.Throws<JsonException>(() => engine.Read<HomeModel>(0, out _));
        Assert.Equal(1, _native.StringsFreed);
    }

    [Fact]
    public void Dispose_destroys_exactly_once()
    {
        var engine = NewEngine();
        engine.Dispose();
        engine.Dispose();
        Assert.Equal(1, _native.Destroyed);
        Assert.Equal(Status.State, engine.Read(Model.Home, 0, out _));
    }

    [Theory]
    [InlineData(1u, 1u, 1u, true)]    // same value
    [InlineData(1u, 1u, 2u, true)]    // major >= 1: a higher minor is fine
    [InlineData(1u, 2u, 1u, false)]   // a lower minor is refused
    [InlineData(1u, 1u, 0u, false)]   // lower minor of the same major
    [InlineData(1u, 2u, 0u, false)]
    public void IsCompatible_rules(uint major, uint minor, uint actualMinor, bool ok)
    {
        uint expected = (major << 16) | minor;
        Assert.Equal(ok, AbiCheck.IsCompatible(expected, (major << 16) | actualMinor));
    }

    [Fact]
    public void IsCompatible_different_major_is_refused()
    {
        Assert.False(AbiCheck.IsCompatible(1u << 16, 2u << 16));
        Assert.False(AbiCheck.IsCompatible(2u << 16, 1u << 16 | 9));
    }

    [Fact]
    public void Abi_missing_export_is_a_mismatch_with_version_zero()
    {
        _native.MissingAbiExport = true;
        Assert.Equal(AbiCheckResult.Mismatch, AbiCheck.Run(_native, out uint actual));
        Assert.Equal(0u, actual);
    }

    [Fact]
    public void Context_is_still_alive_when_the_engine_is_destroyed()
    {
        NewEngine().Dispose();
        Assert.True(_native.ContextAliveAtDestroy);
    }

    [Fact]
    public void Create_with_failing_set_observer_destroys_once_and_returns_null()
    {
        _native.SetObserverStatus = Status.Internal;
        Assert.Null(Engine.Create(_native, _ui, _time, "{}", out int status));
        Assert.Equal(Status.Internal, status);
        Assert.Equal(1, _native.Destroyed);
    }

    [Fact]
    public void Dispatcher_exception_does_not_cross_into_native_code()
    {
        using var engine = NewEngine();
        _ui.Throw = true;
        _native.Raise(EngineEventKind.Settings, 1); // would crash the process if it escaped the callback
    }

    [Fact]
    public void Shutdown_ready_completes_on_the_core_thread_without_the_ui()
    {
        using var engine = NewEngine();
        _native.Raise(EngineEventKind.Settings, 1);
        Assert.False(engine.ShutdownReady.IsCompleted);
        _ui.Throw = true; // a UI thread that is already gone
        _native.Raise(EngineEventKind.ShutdownReady, 2);
        Assert.True(engine.ShutdownReady.IsCompletedSuccessfully);
    }
}
