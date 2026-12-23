#if os(Windows)
import WinSDK

/// Where the Windows `FileStore` differs by design, the shared tests say so with this.
let onWindows = true

/// The Windows `FileStore` has already flushed the move when it calls the `syncDirectory` hook.
func fsync(_ descriptor: Int32) -> Int32 { 0 }

/// Windows ignores permission bits, as root does: the tests that need them are skipped.
func geteuid() -> UInt32 { 0 }

/// The C library's own refuses to replace a file, unlike POSIX.
func rename(_ source: String, _ destination: String) -> Int32 {
    source.withCString(encodedAs: UTF16.self) { from in
        destination.withCString(encodedAs: UTF16.self) { to in
            MoveFileExW(from, to, DWORD(MOVEFILE_REPLACE_EXISTING)) ? 0 : -1
        }
    }
}
#else
let onWindows = false
#endif
