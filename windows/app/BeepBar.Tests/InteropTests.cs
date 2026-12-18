using BeepBar.Core.Interop;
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
    [InlineData(0u, 2u)]          // major 0 requires the exact value: a newer minor is refused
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
    public void Dispose_destroys_exactly_once()
    {
        var engine = NewEngine();
        engine.Dispose();
        engine.Dispose();
        Assert.Equal(1, _native.Destroyed);
        Assert.Equal(Status.State, engine.Read(Model.Home, 0, out _));
    }
}
