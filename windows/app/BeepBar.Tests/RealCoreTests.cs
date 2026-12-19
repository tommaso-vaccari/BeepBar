using System.Runtime.InteropServices;
using BeepBar.Core.Interop;

namespace BeepBar.Tests;

/// <summary>
/// Skips only when BEEPBAR_CORE_DIR is unset on a local run. Under CI ("CI" = "true") it never skips: the test body
/// then fails with a message, so a CI job that lost its Core folder cannot go green.
/// xunit v2 has no dynamic skip, so the attribute sets Skip.
/// </summary>
public sealed class FactRealCoreAttribute : FactAttribute
{
    public const string Variable = "BEEPBAR_CORE_DIR";
    public static bool InCi => Environment.GetEnvironmentVariable("CI") == "true";

    public FactRealCoreAttribute()
    {
        if (string.IsNullOrEmpty(Environment.GetEnvironmentVariable(Variable)) && !InCi)
            Skip = $"{Variable} is not set: no BeepbarCore.dll to load (CI sets it to a folder with the DLL, the Swift runtime and sqlite3.dll)";
    }
}

public class RealCoreTests
{
    // Registered once, and only when the variable is set. Scoped to the Interop assembly: only BeepbarCore is redirected.
    static RealCoreTests()
    {
        var dir = Environment.GetEnvironmentVariable(FactRealCoreAttribute.Variable);
        if (string.IsNullOrEmpty(dir)) return;
        NativeLibrary.SetDllImportResolver(typeof(BeepbarNative).Assembly, (name, _, _) =>
            name == "BeepbarCore" ? NativeLibrary.Load(Path.Combine(dir, "BeepbarCore.dll")) : 0);
    }

    [FactRealCore]
    public void RealCoreAbiVersionMatches()
    {
        Assert.False(string.IsNullOrEmpty(Environment.GetEnvironmentVariable(FactRealCoreAttribute.Variable)),
            $"{FactRealCoreAttribute.Variable} must name the folder with BeepbarCore.dll, the Swift runtime and sqlite3.dll (CI={FactRealCoreAttribute.InCi})");
        Assert.Equal(AbiCheck.Expected, new BeepbarNative().AbiVersion());
        Assert.Equal(AbiCheckResult.Compatible, AbiCheck.Run(new BeepbarNative(), out _));
    }
}
