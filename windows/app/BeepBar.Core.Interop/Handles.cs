using System.Runtime.InteropServices;

namespace BeepBar.Core.Interop;

/// <summary>Owns an engine handle; releasing it calls beepbar_engine_destroy exactly once.</summary>
public sealed class EngineHandle : SafeHandle
{
    private readonly IBeepbarNative _native;
    public EngineHandle(IBeepbarNative native, nint handle) : base(0, true) { _native = native; SetHandle(handle); }
    public override bool IsInvalid => handle == 0;
    protected override bool ReleaseHandle() { _native.EngineDestroy(handle); return true; }
}

/// <summary>A Core-allocated UTF-8 string; releasing it calls beepbar_string_free (the only way to free it).</summary>
public sealed class CoreString : SafeHandle
{
    private readonly IBeepbarNative _native;
    public CoreString(IBeepbarNative native, nint buffer) : base(0, true) { _native = native; SetHandle(buffer); }
    public override bool IsInvalid => handle == 0;
    protected override bool ReleaseHandle() { _native.StringFree(handle); return true; }
    public override string ToString() => IsInvalid ? "" : Marshal.PtrToStringUTF8(handle) ?? "";
}
