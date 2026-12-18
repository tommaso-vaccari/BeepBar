using System.Text.Json;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.Tests;

public class ContractTests
{
    private static string Fixture(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "Fixtures", name));

    [Fact]
    public void Settings_fixture_deserializes()
    {
        var m = ContractJson.Parse<SettingsModel>(Fixture("settings.json"));
        Assert.Equal(12UL, m.Generation);
        Assert.Equal(Language.It, m.Language);
        Assert.Equal(60, m.AutoSync.IntervalMinutes);
        Assert.Equal(@"C:\Users\x\BeepBar", m.RootPath);
    }

    [Fact]
    public void Account_fixture_deserializes()
    {
        var m = ContractJson.Parse<AccountModel>(Fixture("account.json"));
        Assert.Equal(AccountState.Connected, m.State);
        Assert.Null(m.DisplayName);
    }

    [Fact]
    public void SyncStatus_fixture_deserializes()
    {
        var m = ContractJson.Parse<SyncStatusModel>(Fixture("sync-status.json"));
        Assert.Equal(SyncPhase.Running, m.Phase);
        Assert.Equal(480, m.Progress!.Total);
        Assert.Null(m.Summary);
        Assert.Equal(new DateTimeOffset(2026, 12, 18, 14, 0, 0, TimeSpan.Zero), m.NextAutomaticRun);
    }

    [Fact]
    public void Unknown_member_is_rejected()
    {
        var json = Fixture("account.json").Replace("\"displayName\"", "\"extra\":1,\"displayName\"");
        Assert.Throws<JsonException>(() => ContractJson.Parse<AccountModel>(json));
    }

    [Fact]
    public void Missing_member_is_rejected_even_when_nullable()
    {
        var json = Fixture("account.json").Replace(",\"displayName\":null", "");
        Assert.Throws<JsonException>(() => ContractJson.Parse<AccountModel>(json));
    }

    [Fact]
    public void Unknown_enum_string_is_rejected()
    {
        var json = Fixture("account.json").Replace("connected", "bogus");
        Assert.Throws<JsonException>(() => ContractJson.Parse<AccountModel>(json));
    }

    private static string Account(string body) => "{\"schemaVersion\":1,\"generation\":3," + body + "}";

    [Theory]
    [InlineData("{\"SchemaVersion\":1,\"generation\":3,\"state\":\"connected\",\"displayName\":null}")]          // PascalCase key
    [InlineData("{\"SCHEMAVERSION\":1,\"generation\":3,\"state\":\"connected\",\"displayName\":null}")]          // upper-case key
    [InlineData("{\"schemaVersion\":\"1\",\"generation\":3,\"state\":\"connected\",\"displayName\":null}")]      // number as string
    [InlineData("{\"schemaVersion\":1,\"generation\":\"3\",\"state\":\"connected\",\"displayName\":null}")]      // generation as string
    [InlineData("{\"schemaVersion\":1,\"generation\":3,\"state\":\"Connected\",\"displayName\":null}")]          // enum wrong case
    [InlineData("{\"schemaVersion\":1,\"generation\":3,\"state\":\"CONNECTED\",\"displayName\":null}")]
    [InlineData("{\"schemaVersion\":1,\"generation\":3,\"state\":\"connected,expired\",\"displayName\":null}")]  // comma list
    [InlineData("{\"schemaVersion\":1,\"generation\":3,\"state\":0,\"displayName\":null}")]                      // enum as integer
    [InlineData("{\"schemaVersion\":1,\"generation\":3,\"generation\":4,\"state\":\"connected\",\"displayName\":null}")] // duplicate key
    [InlineData("{\"schemaVersion\":2,\"generation\":3,\"state\":\"connected\",\"displayName\":null}")]          // schemaVersion 2
    [InlineData("{\"schemaVersion\":0,\"generation\":3,\"state\":\"connected\",\"displayName\":null}")]
    public void Probe_cases_are_rejected(string json)
    {
        Assert.ThrowsAny<JsonException>(() => ContractJson.Parse<AccountModel>(json));
    }

    [Theory]
    [InlineData("2026-12-18T14:00:00+01:00")]   // not UTC
    [InlineData("2026-12-18T14:00:00")]         // no zone
    [InlineData("2026-12-18T14:00:00+00:00")]   // UTC but not written with Z
    [InlineData("1766066400")]                  // not an ISO string
    [InlineData("2026-12-18Z")]                 // date only
    [InlineData("18 Dec 2026 14:00Z")]          // not ISO-8601
    public void Non_utc_dates_are_rejected(string date)
    {
        var json = Fixture("sync-status.json").Replace("2026-12-18T14:00:00Z", date);
        Assert.ThrowsAny<JsonException>(() => ContractJson.Parse<SyncStatusModel>(json));
    }
}
