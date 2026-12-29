#if os(Windows)
import WinSDK
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Thread identity for the reentrancy check.
@inline(__always)
package func currentThreadToken() -> UInt64 {
#if os(Windows)
    UInt64(GetCurrentThreadId())
#elseif canImport(Darwin)
    UInt64(pthread_mach_thread_np(pthread_self()))
#else
    UInt64(pthread_self())
#endif
}
