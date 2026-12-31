namespace BeepBar.Core.Interop;

public enum AbiCheckResult { Compatible, Mismatch, CoreMissing }

/// <summary>Startup check of docs/windows-c-api.md "Versioning": same major; major 0 needs the exact value.</summary>
public static class AbiCheck
{
    /// <summary>The ABI this shell was built for: major &lt;&lt; 16 | minor. 0.8 adds the updates of excluded files and the check of the sign-in (#978).</summary>
    public const uint Expected = (0u << 16) | 8u;

    public static AbiCheckResult Run(IBeepbarNative native, out uint actual)
    {
        actual = 0;
        try { actual = native.AbiVersion(); }
        catch (EntryPointNotFoundException)
        {
            return AbiCheckResult.Mismatch; // a DLL without beepbar_abi_version is 0.0 (docs/windows-c-api.md, version table)
        }
        catch (Exception e) when (e is DllNotFoundException or BadImageFormatException)
        {
            return AbiCheckResult.CoreMissing;
        }
        return IsCompatible(Expected, actual) ? AbiCheckResult.Compatible : AbiCheckResult.Mismatch;
    }

    public static bool IsCompatible(uint expected, uint actual)
    {
        uint major = expected >> 16;
        if (major != actual >> 16) return false;
        return major == 0 ? expected == actual : actual >= expected;
    }
}
