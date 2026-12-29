using BeepBar.App;
using BeepBar.Core.Interop;
using Microsoft.Extensions.Time.Testing;

namespace BeepBar.Tests;

public class CourseListVisibilityTests
{
    private readonly FakeBeepbarNative _native = new();
    private Engine? _engine;
    private readonly CourseListVisibility _list;

    public CourseListVisibilityTests() => _list = new(() => _engine);

    private void Start() => _engine = Engine.Create(_native, new FakeDispatcher(), new FakeTimeProvider(), "{}", out _)!;
    private IEnumerable<string> Told => _native.Signals.Where(signal => signal.StartsWith("list ", StringComparison.Ordinal));

    [Fact]
    public void The_first_surface_shows_the_list_and_the_last_one_hides_it()
    {
        Start();
        _list.Show(CourseSurface.Window, true);
        _list.Show(CourseSurface.TrayPanel, true);
        _list.Show(CourseSurface.Window, true); // brought to the front again
        _list.Show(CourseSurface.Window, false); // closed or minimised: the panel still lists them
        Assert.Equal(["list True"], Told);
        _list.Show(CourseSurface.TrayPanel, false);
        _list.Show(CourseSurface.FirstRun, false); // never shown
        Assert.Equal(["list True", "list False"], Told);
        _list.Show(CourseSurface.Window, true);
        Assert.Equal(["list True", "list False", "list True"], Told);
    }

    [Fact]
    public void The_pictures_are_told_when_the_first_surface_comes_and_the_last_one_goes()
    {
        var told = new List<bool>();
        var list = new CourseListVisibility(() => _engine, told.Add);
        list.Show(CourseSurface.TrayPanel, false);
        list.Show(CourseSurface.TrayPanel, true); // also before the engine is there
        list.Show(CourseSurface.Window, true);
        list.Show(CourseSurface.TrayPanel, false);
        list.Show(CourseSurface.Window, false);
        Assert.Equal([true, false], told);
    }

    [Fact]
    public void A_surface_that_appears_before_the_engine_is_told_once_it_starts()
    {
        _list.Show(CourseSurface.FirstRun, true);
        Start();
        _list.EngineStarted();
        _list.EngineStarted();
        Assert.Equal(["list True"], Told);
    }

    [Fact]
    public void A_start_in_the_background_tells_nothing()
    {
        Start();
        _list.EngineStarted();
        _list.Show(CourseSurface.TrayPanel, false);
        Assert.Empty(Told);
    }

    [Fact]
    public void What_the_engine_did_not_take_is_sent_at_the_next_change()
    {
        Start();
        var engine = _engine!;
        _engine = null; // quitting
        _list.Show(CourseSurface.Window, true);
        _engine = engine;
        _list.Show(CourseSurface.TrayPanel, true);
        Assert.Equal(["list True"], Told);
    }
}
