using System.Text.Json.Nodes;
using BeepBar.App;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.Tests;

/// <summary>Which Moodle pictures are loaded, and when they go (#810).</summary>
public sealed class CoursePicturesTests : IDisposable
{
    private static readonly (int, long) List = (Model.Courses, 0);
    private readonly Dictionary<(int Model, long Argument), string> _documents;
    private readonly FixtureNative _native;
    private readonly Engine _engine;
    private readonly CoursePictures<string> _pictures;
    private readonly List<long> _asked = [];
    private readonly List<string> _seen = [];
    private int _status = Status.Ok, _dropped;
    private Func<byte[], Task<string?>> _decode = bytes => Task.FromResult<string?>($"picture {bytes[0]}");

    public CoursePicturesTests()
    {
        using var json = typeof(CoursePicturesTests).Assembly.GetManifestResourceStream("BeepBar.Harness.Fixtures.json")!;
        _documents = new ParityFixtures(json).Documents("WinHome");
        Address(101, "https://example.invalid/101.jpg");
        Address(102, "https://example.invalid/102.jpg");
        Address(105, "https://example.invalid/105.jpg"); // not synced
        _native = new FixtureNative(_documents) { Folders = (name, arguments) => { if (name == nameof(FixtureNative.CourseLoadImage)) _asked.Add((long)arguments[0]!); return _status; } };
        _engine = Engine.Create(_native, new FakeDispatcher(), new ParityClock(), "{}", out _)!;
        _pictures = new(() => _engine, bytes => _decode(bytes), () => _dropped++);
        _pictures.Changed += Saw;
    }

    public void Dispose() => _engine.Dispose();

    private void Look() => _pictures.Show(true);
    private void Saw(long course, string? picture) => _seen.Add($"{course} {picture ?? "gone"}");

    private void Address(long course, string? address)
    {
        var list = JsonNode.Parse(_documents[List])!;
        list["courses"]!.AsArray().First(other => (long)other!["id"]! == course)!["imageUrl"] = address;
        _documents[List] = list.ToJsonString();
    }

    private void Arrives(long course, byte what)
    {
        _native.Images[course] = [what];
        _pictures.Published(EngineEventKind.CourseImages);
    }

    [Fact]
    public void A_course_on_screen_gets_its_picture_and_is_asked_for_once()
    {
        Look();
        Assert.Null(_pictures.Of(101));
        Assert.Null(_pictures.Of(101));
        Assert.Equal([101], _asked);
        Arrives(101, 7);
        Assert.Equal(["101 picture 7"], _seen);
        Assert.Equal("picture 7", _pictures.Of(101));
        _pictures.Published(EngineEventKind.Courses); // the same list
        _pictures.Published(EngineEventKind.CourseImages);
        Assert.Equal([101], _asked);
        Assert.Single(_seen);
    }

    [Fact]
    public void Only_a_synced_course_with_a_picture_is_asked_for()
    {
        Look();
        foreach (long course in new long[] { 103, 105, 999 }) Assert.Null(_pictures.Of(course));
        Assert.Empty(_asked);
    }

    [Fact]
    public void What_the_engine_refuses_before_the_sign_in_is_asked_for_after_it()
    {
        Look();
        _status = Status.NotSignedIn;
        _pictures.Of(101);
        _status = Status.Ok;
        _pictures.Published(EngineEventKind.Account);
        _pictures.Published(EngineEventKind.Courses);
        Assert.Equal([101, 101], _asked);
    }

    [Fact]
    public void An_address_that_comes_after_the_course_is_drawn_is_used()
    {
        Look();
        _pictures.Of(103);
        Address(103, "https://example.invalid/103.jpg");
        _pictures.Published(EngineEventKind.Courses);
        Assert.Equal([103], _asked);
    }

    [Fact]
    public void Nothing_is_read_or_asked_for_while_nothing_is_on_screen()
    {
        Look();
        _pictures.Of(103);
        _pictures.Show(false);
        Address(103, "https://example.invalid/103.jpg");
        _pictures.Published(EngineEventKind.Courses);
        _pictures.Published(EngineEventKind.Account);
        Assert.Null(_pictures.Of(101));
        Assert.Empty(_asked);
        Look(); // the tiles that stayed do not ask again
        Assert.Equal([103, 101], _asked);
    }

    [Fact]
    public void A_sign_out_drops_every_picture_and_the_one_on_its_way()
    {
        var decoding = new TaskCompletionSource<string?>();
        Look();
        _pictures.Of(101);
        _pictures.Of(102);
        Arrives(101, 1);
        _decode = _ => decoding.Task;
        Arrives(102, 2);
        var list = JsonNode.Parse(_documents[List])!;
        list["courses"] = new JsonArray();
        _documents[List] = list.ToJsonString();
        _pictures.Published(EngineEventKind.Account);
        decoding.SetResult("late");
        Assert.Equal(["101 picture 1", "101 gone"], _seen);
        Assert.Null(_pictures.Of(101));
        Assert.Null(_pictures.Of(102));
    }

    [Fact]
    public void A_sign_out_with_the_window_closed_drops_them_too()
    {
        Look();
        _pictures.Of(101);
        Arrives(101, 1);
        _pictures.Show(false);
        Address(101, null);
        _pictures.Published(EngineEventKind.Account);
        Assert.Equal(1, _dropped);
        Address(101, "https://example.invalid/101.jpg");
        Assert.Null(_pictures.Of(101));
    }

    [Fact]
    public void A_new_address_replaces_the_picture()
    {
        Look();
        _pictures.Of(101);
        Arrives(101, 1);
        Address(101, "https://example.invalid/new.jpg");
        _pictures.Published(EngineEventKind.Courses);
        Arrives(101, 2);
        Assert.Equal([101, 101], _asked);
        Assert.Equal(["101 picture 1", "101 gone", "101 picture 2"], _seen);
    }

    [Fact]
    public void The_picture_of_the_new_address_wins_over_one_that_was_on_its_way()
    {
        Look();
        _pictures.Of(101);
        Address(101, "https://example.invalid/new.jpg");
        _pictures.Published(EngineEventKind.Courses);
        var old = new TaskCompletionSource<string?>();
        var decode = _decode;
        _decode = _ => old.Task;
        Arrives(101, 1);
        _decode = decode;
        Arrives(101, 2);
        old.SetResult("old");
        Assert.Equal("picture 2", _pictures.Of(101));
        Assert.Equal(["101 picture 2"], _seen);
    }

    [Fact]
    public void Who_hears_that_a_picture_went_may_ask_for_the_next_one()
    {
        Look();
        _pictures.Changed += (course, _) => _pictures.Of(course);
        foreach (long course in new long[] { 101, 102 }) { _pictures.Of(course); Arrives(course, 1); }
        Address(101, "https://example.invalid/new.jpg");
        Address(102, "https://example.invalid/new.jpg");
        _pictures.Published(EngineEventKind.Courses);
        Assert.Equal([101, 102, 101, 102], _asked);
    }

    [Fact]
    public void What_cannot_be_decoded_leaves_the_colour_and_is_not_asked_for_again()
    {
        _decode = _ => Task.FromResult<string?>(null);
        Look();
        _pictures.Of(101);
        Arrives(101, 1);
        _pictures.Published(EngineEventKind.Courses);
        Assert.Null(_pictures.Of(101));
        Assert.Equal([101], _asked);
        Assert.Empty(_seen);
    }

    private void Loading(bool isLoading)
    {
        var list = JsonNode.Parse(_documents[List])!;
        (list["isLoading"], list["freshness"]) = (isLoading, "current");
        _documents[List] = list.ToJsonString();
        _pictures.Published(EngineEventKind.Courses);
    }

    [Fact]
    public void A_picture_that_is_missing_is_asked_for_once_when_a_list_is_confirmed() // #918 A11-F04
    {
        _decode = bytes => Task.FromResult(bytes[0] == 1 ? "picture 1" : null);
        Look();
        _pictures.Of(101);
        _pictures.Of(102);
        Arrives(101, 1); // 102 never arrives
        Loading(true);
        Assert.Equal([101, 102], _asked);
        Loading(false);
        Assert.Equal([101, 102, 102], _asked);
        Loading(false); // the same list
        Assert.Equal([101, 102, 102], _asked);
        Assert.Equal(["101 picture 1"], _seen);
    }

    [Fact]
    public void No_more_are_held_than_the_limit()
    {
        var list = JsonNode.Parse(_documents[List])!;
        var one = list["courses"]!.AsArray().First(course => (long)course!["id"]! == 101)!;
        list["courses"] = new JsonArray([.. Enumerable.Range(1, 60).Select(id => { var course = one.DeepClone(); course["id"] = id; return course; })]);
        _documents[List] = list.ToJsonString();
        Look();
        for (int id = 1; id <= 60; id++) _pictures.Of(id);
        Assert.Equal(CoursePictures<string>.Capacity, _asked.Count);
    }

    [Theory]
    [InlineData(1024, 512, 512, 256)]
    [InlineData(300, 3000, 51, 512)]
    [InlineData(40, 20, 40, 20)] // never made larger
    [InlineData(5000, 1, 512, 1)]
    public void A_picture_is_decoded_small(uint wide, uint high, uint fitWide, uint fitHigh) => Assert.Equal((fitWide, fitHigh), CoursePicture.Fit(wide, high));

    [Theory]
    [InlineData(8001, 5000)]
    [InlineData(uint.MaxValue, uint.MaxValue)]
    [InlineData(0, 10)]
    public void A_picture_too_large_is_not_decoded(uint wide, uint high) => Assert.Null(CoursePicture.Fit(wide, high));

    [Fact]
    public void A_tile_shows_the_middle_of_the_picture_over_the_colour()
    {
        // 6 × 2: the outer columns are red and must not show. The middle square is white, black / half clear, clear.
        byte[] red = [0, 0, 255, 255], white = [255, 255, 255, 255], black = [0, 0, 0, 255], half = [100, 100, 100, 128], clear = [0, 0, 0, 0];
        var picture = new CoursePicture(6, 2, [.. red, .. red, .. white, .. black, .. red, .. red, .. red, .. red, .. half, .. clear, .. red, .. red]);
        byte[] square = picture.Square(2, 10, 20, 30);
        Assert.Equal([255, 255, 255, 255, 0, 0, 0, 255, 105, 110, 115, 255, 10, 20, 30, 255], square);
        Assert.Equal([89, 89, 89, 255], picture.Square(1, 0, 0, 0)); // (255 + 0 + 100 + 0) / 4
        Assert.Equal(4 * 4 * 4, picture.Square(4, 0, 0, 0).Length); // a source smaller than the tile
    }
}
