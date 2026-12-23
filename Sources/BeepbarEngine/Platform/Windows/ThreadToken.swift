#if os(Windows)
import WinSDK
#endif

/// Thread identity for the reentrancy check. Only Windows creates an engine (`EngineFactory`), so the
/// non-Windows value is never compared against a live callback.
@inline(__always)
package func currentThreadToken() -> UInt64 {
#if os(Windows)
    UInt64(GetCurrentThreadId())
#else
    0
#endif
}
