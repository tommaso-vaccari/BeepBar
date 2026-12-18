using System.Reflection;
using System.Runtime.InteropServices;
using BeepBar.Core.Interop;

namespace BeepBar.Tests;

/// <summary>Skips itself (xunit v2 has no dynamic skip: the attribute sets Skip) unless BEEPBAR_CORE_DIR names a folder.</summary>
public sealed class FactRealCoreAttribute : FactAttribute
{
    public const string Variable = "BEEPBAR_CORE_DIR";
    public FactRealCoreAttribute()
    {
        if (string.IsNullOrEmpty(Environment.GetEnvironmentVariable(Variable)))
            Skip = $"{Variable} is not set: no BeepbarCore.dll to load (CI sets it to a folder with the DLL, the Swift runtime and sqlite3.dll)";
    }
}

public class RealCoreTests
{
    [FactRealCore]
    public void RealCoreAbiVersionMatches()
    {
        var dir = Environment.GetEnvironmentVariable(FactRealCoreAttribute.Variable)!;
        // Scoped to this assembly: only BeepbarCore is redirected, to the folder, so its dependencies resolve there too.
        NativeLibrary.SetDllImportResolver(typeof(BeepbarNative).Assembly, (name, _, _) =>
            name == "BeepbarCore" ? NativeLibrary.Load(Path.Combine(dir, "BeepbarCore.dll")) : 0);

        Assert.Equal(AbiCheck.Expected, new BeepbarNative().AbiVersion());
        Assert.Equal(AbiCheckResult.Compatible, AbiCheck.Run(new BeepbarNative(), out _));
    }
}
