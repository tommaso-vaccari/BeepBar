using System.Security.AccessControl;
using System.Runtime.Versioning;
using System.Security.Principal;
using BeepBar.App;

namespace BeepBar.Tests;

/// <summary>The data folder (#471) holds the settings, the logs and the browser of the sign-in.</summary>
[SupportedOSPlatform("windows")]
public sealed class DataFolderTests : IDisposable
{
    private readonly DirectoryInfo _root = Directory.CreateTempSubdirectory("beepbar-data-");

    public void Dispose() => _root.Delete(recursive: true);

    private static List<FileSystemAccessRule> Rules(FileSystemSecurity security) =>
        [.. security.GetAccessRules(includeExplicit: true, includeInherited: true, typeof(SecurityIdentifier)).Cast<FileSystemAccessRule>()];

    private static string[] Expected() =>
        [.. new[] { WindowsIdentity.GetCurrent().User!.Value, "S-1-5-18", "S-1-5-32-544" }.Order()]; // the user, SYSTEM, Administrators

    [Fact]
    public void A_new_folder_is_for_the_user_and_the_machine_only()
    {
        string path = Path.Combine(_root.FullName, "BeepBar");
        DataFolder.Create(path);

        var security = new DirectoryInfo(path).GetAccessControl();
        Assert.True(security.AreAccessRulesProtected);
        Assert.Equal(WindowsIdentity.GetCurrent().User, security.GetOwner(typeof(SecurityIdentifier)));
        var rules = Rules(security);
        Assert.Equal(Expected(), rules.Select(rule => rule.IdentityReference.Value).Order());
        Assert.All(rules, rule => Assert.Equal((AccessControlType.Allow, FileSystemRights.FullControl, InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit),
            (rule.AccessControlType, rule.FileSystemRights, rule.InheritanceFlags)));

        string file = Path.Combine(path, "settings.json");
        File.WriteAllText(file, "{}");
        Assert.Equal(Expected(), Rules(new FileInfo(file).GetAccessControl()).Select(rule => rule.IdentityReference.Value).Order());
    }

    [Fact]
    public void A_folder_that_is_there_is_left_as_it_is()
    {
        string path = _root.CreateSubdirectory("BeepBar").FullName;
        DataFolder.Create(path);
        Assert.False(new DirectoryInfo(path).GetAccessControl().AreAccessRulesProtected);
    }

    [Fact]
    public void The_first_file_of_a_run_makes_the_folder_private()
    {
        string path = Path.Combine(_root.FullName, "BeepBar");
        new CrashMarker(Path.Combine(path, "running.json")).Begin("4.1.0", DateTimeOffset.UnixEpoch, DateTimeOffset.UnixEpoch);
        Assert.True(new DirectoryInfo(path).GetAccessControl().AreAccessRulesProtected);
    }
}
