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
        Check<StudyTimerModel>("studyTimer");
        Check<TicksModel>("ticks");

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

    /// <summary>The generated reader and the serializer must agree on every fixture, and on every fixture with one
    /// member removed, renamed, repeated or replaced with a value of another kind.</summary>
    [Fact]
    public void The_generated_reader_keeps_the_rules_of_the_serializer()
    {
        int accepted = 0, rejected = 0;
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
        Check<StudyTimerModel>("studyTimer");
        Check<TicksModel>("ticks");
        Assert.True(accepted > 100 && rejected > 1000, $"{accepted} accepted, {rejected} rejected");

        void Check<T>(string folder) where T : IReadModel
        {
            var seen = new HashSet<string>(); // one place for each member and kind of value is enough
            foreach (string path in Directory.GetFiles(Path.Combine(FixtureRoot, folder), "*.json"))
            {
                var root = JsonNode.Parse(File.ReadAllText(path))!;
                Compare<T>(root.ToJsonString(), path);
                Change(root, "");

                void Change(JsonNode? node, string at)
                {
                    if (node is JsonArray list) { foreach (var item in list) Change(item, at + "[]"); return; }
                    if (node is not JsonObject members) return;
                    foreach (string key in members.Select(m => m.Key).ToArray())
                    {
                        string place = $"{at}.{key}";
                        var value = members[key];
                        Change(value, place);
                        if (!seen.Add($"{place} {value?.GetValueKind()}")) continue;
                        members.Remove(key);
                        Compare<T>(root.ToJsonString(), $"{path} without {place}");
                        foreach (string other in new[] { "null", "true", "-1", "1.5", "1.0", "99999999999", "\"other\"", "\"\"", "{}", "[]", "\"2026-12-18T14:00:00+01:00\"" })
                        {
                            members[key] = JsonNode.Parse(other);
                            Compare<T>(root.ToJsonString(), $"{path} with {place} = {other}");
                        }
                        members[key] = "marker";
                        string marked = root.ToJsonString(), one = $"\"{key}\":\"marker\"", original = $"\"{key}\":{value?.ToJsonString() ?? "null"}";
                        Compare<T>(marked.Replace(one, $"{original},{original}"), $"{path} with {place} twice");
                        Compare<T>(marked.Replace(one, $"{original},\"unknown\":[{{}}]"), $"{path} with a new member by {place}");
                        Compare<T>(marked.Replace(one, $"\"{char.ToUpperInvariant(key[0])}{key[1..]}\":{value?.ToJsonString() ?? "null"}"), $"{path} with {place} in another case");
                        members[key] = value;
                    }
                }
            }
        }

        void Compare<T>(string json, string what) where T : IReadModel
        {
            string? expected = Read(() => JsonSerializer.Deserialize<T>(json, ContractJson.Runtime)!), actual = Read(() => ContractJson.ParseReadModel<T>(json));
            if (expected is null) rejected++; else accepted++;
            Assert.True(expected == actual, $"{what}: {expected ?? "rejected"} before, {actual ?? "rejected"} now");

            static string? Read(Func<T> read)
            {
                try
                {
                    var model = read();
                    return model.SchemaVersion == ContractJson.SchemaVersion ? JsonSerializer.Serialize(model, ContractJson.Strict) : null;
                }
                catch (JsonException) { return null; }
            }
        }
    }

    [Theory]
    [InlineData("null")]
    [InlineData("[]")]
    [InlineData("1")]
    [InlineData("")]
    [InlineData("{")]
    public void A_document_that_is_not_a_model_is_rejected(string json) =>
        Assert.ThrowsAny<JsonException>(() => ContractJson.ParseReadModel<AccountModel>(json));

    /// <summary>The generated reader refuses what the serializer let through here: a repeated member it does not know, and a
    /// null in a list that cannot hold one.</summary>
    [Theory]
    [InlineData("\"later\":1,\"later\":2")]
    [InlineData("\"later\":{\"a\":1,\"a\":2}")]
    public void A_repeated_unknown_member_is_rejected(string members)
    {
        string json = JsonNode.Parse(Fixture("account", "SettingsAccount"))!.ToJsonString();
        Assert.ThrowsAny<JsonException>(() => ContractJson.ParseReadModel<AccountModel>($"{{{members},{json[1..]}"));
    }

    [Fact]
    public void A_null_in_a_list_is_rejected()
    {
        var json = JsonNode.Parse(Fixture("course", "Course"))!;
        json["lessons"] = new JsonArray((JsonNode?)null);
        Assert.ThrowsAny<JsonException>(() => ContractJson.ParseReadModel<CourseModel>(json.ToJsonString()));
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
