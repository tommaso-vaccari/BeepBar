using System.Text;
using System.Text.Json;
using BeepBar.App;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.Tests;

/// <summary>The harness state must be what the Core could send: a page that only works with an impossible model proves nothing.</summary>
public class ParityFixtureTests
{
    private static ParityFixtures Shipped()
    {
        using var json = typeof(ParityFixtureTests).Assembly.GetManifestResourceStream("BeepBar.Harness.Fixtures.json")!;
        return new ParityFixtures(json);
    }

    private static ParityFixtures From(string json) => new(new MemoryStream(Encoding.UTF8.GetBytes(json)));

    [Fact]
    public void Every_board_has_documents_that_follow_the_contract()
    {
        var fixtures = Shipped();
        Assert.NotEmpty(fixtures.Boards);
        foreach (string board in fixtures.Boards)
            foreach (var ((model, _), json) in fixtures.Documents(board))
                _ = model switch
                {
                    Model.Home => (object)ContractJson.Parse<HomeModel>(json),
                    Model.Tray => ContractJson.Parse<TrayModel>(json),
                    Model.SyncStatus => ContractJson.Parse<SyncStatusModel>(json),
                    Model.Settings => ContractJson.Parse<SettingsModel>(json),
                    Model.Course => ContractJson.Parse<CourseModel>(json),
                    Model.Courses => ContractJson.Parse<CoursesModel>(json),
                    Model.News => ContractJson.Parse<NewsModel>(json),
                    Model.Account => ContractJson.Parse<AccountModel>(json),
                    Model.PendingChoices => ContractJson.Parse<PendingChoicesModel>(json),
                    Model.Organize => ContractJson.Parse<OrganizeModel>(json),
                    Model.ModuleFolders => ContractJson.Parse<ModuleFoldersModel>(json),
                    Model.Root => ContractJson.Parse<RootModel>(json),
                    Model.Watchlist => ContractJson.Parse<WatchlistModel>(json),
                    Model.Playback => ContractJson.Parse<PlaybackModel>(json),
                    Model.Notifications => ContractJson.Parse<NotificationsModel>(json),
                    Model.StudyTimer => ContractJson.Parse<StudyTimerModel>(json),
                    _ => throw new InvalidOperationException($"Check model {model} here."),
                };
    }

    [Fact]
    public void A_board_replaces_only_the_members_it_names()
    {
        var fixtures = From("""{"base":{"tray":{"icon":"idle","progress":null}},"boards":{"A":{"tray":{"progress":0.5}},"B":{}}}""");
        Assert.Equal("""{"icon":"idle","progress":0.5}""", fixtures.Documents("A")[(Model.Tray, 0)]);
        Assert.Equal("""{"icon":"idle","progress":null}""", fixtures.Documents("B")[(Model.Tray, 0)]);
    }

    [Fact]
    public void A_board_can_start_from_another_one()
    {
        var fixtures = From("""{"base":{"tray":{"icon":"idle"},"home":{"a":1}},"boards":{"A":{"tray":{"icon":"busy"}},"B":{"like":"A","home":{"a":2}}}}""");
        Assert.Equal(("""{"icon":"busy"}""", """{"a":2}"""), (fixtures.Documents("B")[(Model.Tray, 0)], fixtures.Documents("B")[(Model.Home, 0)]));
    }

    [Fact]
    public void An_unknown_board_or_model_fails()
    {
        Assert.Throws<ArgumentException>(() => Shipped().Documents("Nope"));
        Assert.Throws<JsonException>(() => From("""{"base":{"tray":{}},"boards":{"A":{"home":{}}}}""").Documents("A"));
        Assert.Throws<JsonException>(() => From("""{"base":{"trey":{}},"boards":{"A":{}}}""").Documents("A"));
    }

    [Fact]
    public void The_fixture_engine_is_read_like_the_real_one()
    {
        using var engine = Engine.Create(new FixtureNative(Shipped().Documents("SelfTest")), new FakeDispatcher(), new ParityClock(), "{}", out int status)!;
        Assert.Equal(Status.Ok, status);
        Assert.Equal(Status.Ok, engine.Read<TrayModel>(0, out var tray));
        Assert.Equal(0.5, tray!.Progress);
        Assert.Equal(Status.Ok, engine.Read<CourseModel>(102, out var course));
        Assert.Equal(102, course!.Course.Id);
        Assert.Equal(Status.NotFound, engine.Read<CourseModel>(999, out _));
        Assert.Equal(Status.NotFound, engine.Read<TourModel>(0, out _));
    }

    [Fact]
    public void The_clock_shows_the_boards_moment_on_any_machine() =>
        Assert.Equal(new DateTime(2026, 12, 2, 10, 43, 0), new ParityClock().GetLocalNow().DateTime);
}
