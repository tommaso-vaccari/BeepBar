using System.Text.Json;
using System.Text.Json.Nodes;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.Tests;

public class ContractTests
{
    private static readonly string FixtureRoot = Path.Combine(AppContext.BaseDirectory, "ContractFixtures");

    internal static string Fixture(string folder, string name) =>
        File.ReadAllText(Path.Combine(FixtureRoot, folder, name + ".json"));

    [Fact]
    public void Every_golden_fixture_round_trips_with_generated_models()
    {
        var checkedPaths = new List<string>();
        Check<AccountModel>("account");
        Check<CourseModel>("course");
        Check<CoursesModel>("courses");
        Check<HomeModel>("home");
        Check<ModuleFoldersModel>("moduleFolders");
        Check<NewsModel>("news");
        Check<NotificationsModel>("notifications");
        Check<OrganizeModel>("organize");
        Check<PendingChoicesModel>("pendingChoices");
        Check<SettingsModel>("settings");
        Check<SyncStatusModel>("syncStatus");
        Check<TourModel>("tour");
        Check<TrayModel>("tray");
        Check<PlaybackModel>("playback");
        Check<RootModel>("root");
        Check<WatchlistModel>("watchlist");
        Check<SitesModel>("sites");

        Assert.Equal(Directory.GetFiles(FixtureRoot, "*.json", SearchOption.AllDirectories).Order(), checkedPaths.Order());

        void Check<T>(string folder) where T : IReadModel
        {
            var files = Directory.GetFiles(Path.Combine(FixtureRoot, folder), "*.json");
            Assert.NotEmpty(files);
            foreach (string path in files)
            {
                string original = File.ReadAllText(path);
                var model = ContractJson.Parse<T>(original);
                var encoded = JsonSerializer.SerializeToNode(model, ContractJson.Strict);
                Assert.True(JsonNode.DeepEquals(JsonNode.Parse(original), encoded), $"Round trip changed {path}");
                checkedPaths.Add(path);
            }
        }
    }

    [Theory]
    [InlineData("\"schemaVersion\":1", "\"SchemaVersion\":1")]
    [InlineData("\"schemaVersion\":1", "\"SCHEMAVERSION\":1")]
    [InlineData("\"schemaVersion\":1", "\"schemaVersion\":\"1\"")]
    [InlineData("\"generation\":7", "\"generation\":\"7\"")]
    [InlineData("\"state\":\"connected\"", "\"state\":\"Connected\"")]
    [InlineData("\"state\":\"connected\"", "\"state\":\"CONNECTED\"")]
    [InlineData("\"state\":\"connected\"", "\"state\":\"connected,expired\"")]
    [InlineData("\"state\":\"connected\"", "\"state\":\"bogus\"")]
    [InlineData("\"state\":\"connected\"", "\"state\":0")]
    [InlineData("\"generation\":7", "\"generation\":7,\"generation\":4")]
    [InlineData("\"schemaVersion\":1", "\"schemaVersion\":2")]
    [InlineData("\"schemaVersion\":1", "\"schemaVersion\":0")]
    [InlineData("\"feedback\":null", "\"extra\":1,\"feedback\":null")]
    public void Invalid_members_are_rejected(string original, string replacement)
    {
        string fixture = JsonNode.Parse(Fixture("account", "SettingsAccount"))!.ToJsonString();
        Assert.Contains(original, fixture);
        string json = fixture.Replace(original, replacement);
        Assert.ThrowsAny<JsonException>(() => ContractJson.Parse<AccountModel>(json));
    }

    [Fact]
    public void Missing_required_nullable_member_is_rejected()
    {
        var json = JsonNode.Parse(Fixture("account", "SettingsAccount"))!.AsObject();
        Assert.True(json.Remove("feedback"));
        Assert.ThrowsAny<JsonException>(() => ContractJson.Parse<AccountModel>(json.ToJsonString()));
    }

    [Theory]
    [InlineData("2026-12-18T14:00:00+01:00")]
    [InlineData("2026-12-18T14:00:00")]
    [InlineData("2026-12-18T14:00:00+00:00")]
    [InlineData("1766066400")]
    [InlineData("2026-12-18Z")]
    [InlineData("18 Dec 2026 14:00Z")]
    public void Non_utc_dates_are_rejected(string date)
    {
        var json = JsonNode.Parse(Fixture("syncStatus", "TraySyncing"))!.AsObject();
        json["nextAutomaticRun"] = date;
        Assert.ThrowsAny<JsonException>(() => ContractJson.Parse<SyncStatusModel>(json.ToJsonString()));
    }

    [Fact]
    public void Fractional_utc_dates_keep_their_precision()
    {
        const string date = "2026-12-18T14:20:00.1234567Z";
        var json = JsonNode.Parse(Fixture("syncStatus", "TraySyncing"))!.AsObject();
        json["nextAutomaticRun"] = date;
        var snapshot = ContractJson.Parse<SyncStatusModel>(json.ToJsonString());
        var encoded = JsonSerializer.SerializeToNode(snapshot, ContractJson.Strict);
        Assert.Equal(date, (string?)encoded!["nextAutomaticRun"]);
    }
}
