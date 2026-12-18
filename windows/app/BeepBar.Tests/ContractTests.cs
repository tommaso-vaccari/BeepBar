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
}
