using System.Security.AccessControl;
using System.Security.Principal;

namespace BeepBar.App;

/// <summary>Where BeepBar keeps its data. The app gets there before the engine, so it makes the folder (#471).</summary>
internal static class DataFolder
{
    /// <summary>
    /// A new folder is for the user, SYSTEM and Administrators only, and takes nothing from the profile around it.
    /// One that is there is left as it is: tightening it would rewrite what another process may be using.
    /// </summary>
    public static void Create(string path)
    {
        if (!OperatingSystem.IsWindows()) { Directory.CreateDirectory(path); return; } // says so to the analyzer
        var security = new DirectorySecurity();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        using var user = WindowsIdentity.GetCurrent();
        security.SetOwner(user.User!); // not Administrators, which own what an elevated BeepBar makes
        foreach (var who in new[] { user.User!, new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null), new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null) })
            security.AddAccessRule(new(who, FileSystemRights.FullControl, InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None, AccessControlType.Allow));
        new DirectoryInfo(path).Create(security); // does nothing when it is there
    }
}
