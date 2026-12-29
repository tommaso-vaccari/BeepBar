using System.Xml.Linq;
using BeepBar.App;

namespace BeepBar.Tests;

public sealed class UpdateTests
{
    [Fact]
    public void The_app_checks_updates_with_the_key_the_Mac_app_trusts()
    {
        string folder = Path.Combine(AppContext.BaseDirectory, "UpdateConfig");
        var plist = XDocument.Load(Path.Combine(folder, "Info.plist")).Descendants("key").First(k => k.Value == "SUPublicEDKey");
        var key = XDocument.Load(Path.Combine(folder, "BeepBar.App.csproj")).Descendants("BeepBarUpdateKey").Single();
        Assert.Equal(((XElement)plist.NextNode!).Value, key.Value);
    }
}
