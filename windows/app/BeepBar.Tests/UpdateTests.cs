using System.Xml.Linq;
using BeepBar.App;

namespace BeepBar.Tests;

public sealed class UpdateTests
{
    private bool _syncing;
    private int _asked;
    private readonly List<string> _installed = [];
    private readonly UpdateInstall _update;

    public UpdateTests() => _update = new(() => _syncing, () => _asked++, () => { }, _installed.Add);

    [Fact]
    public void Installs_at_once_when_nothing_syncs()
    {
        _update.Downloaded("a.msi");
        Assert.Equal(["a.msi"], _installed);
        Assert.Equal(0, _asked);
    }

    [Fact]
    public void Waits_for_the_running_sync()
    {
        _syncing = true;
        _update.Downloaded("a.msi");
        _update.SyncChanged();
        Assert.Empty(_installed);
        Assert.Equal(1, _asked);
        _syncing = false;
        _update.SyncChanged();
        _update.SyncChanged();
        Assert.Equal(["a.msi"], _installed);
    }

    [Fact]
    public void A_postponed_update_is_not_installed_when_the_sync_ends()
    {
        _syncing = true;
        _update.Downloaded("a.msi");
        _update.Postpone();
        _syncing = false;
        _update.SyncChanged();
        Assert.Empty(_installed);
    }

    [Fact]
    public void A_second_download_while_waiting_replaces_the_first_without_asking_again()
    {
        _syncing = true;
        _update.Downloaded("a.msi");
        _update.Downloaded("b.msi");
        _syncing = false;
        _update.SyncChanged();
        Assert.Equal(["b.msi"], _installed);
        Assert.Equal(1, _asked);
    }

    [Fact]
    public void The_app_checks_updates_with_the_key_the_Mac_app_trusts()
    {
        string folder = Path.Combine(AppContext.BaseDirectory, "UpdateConfig");
        var plist = XDocument.Load(Path.Combine(folder, "Info.plist")).Descendants("key").First(k => k.Value == "SUPublicEDKey");
        var key = XDocument.Load(Path.Combine(folder, "BeepBar.App.csproj")).Descendants("BeepBarUpdateKey").Single();
        Assert.Equal(((XElement)plist.NextNode!).Value, key.Value);
    }
}
