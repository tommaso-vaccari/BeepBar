import Foundation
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
/// Whether new files can be made in `folder`, which stays readable either way.
func setWritable(_ folder: URL, _ writable: Bool) throws {
    let native = folder.path.replacingOccurrences(of: "/", with: "\\")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: #"C:\Windows\System32\icacls.exe"#)
    process.arguments = [native] + (writable ? ["/remove:d", "*S-1-1-0"] : ["/deny", "*S-1-1-0:(WD,AD)"])
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteNoPermission) }
}

/// Runs `body` while another program has `file` open: to read it, as a PDF reader does (BeepBar can read the file and not
/// move it), or to write it, as Word does (BeepBar cannot read it either).
@discardableResult
func whileOpenElsewhere<T>(_ file: URL, forWriting: Bool, _ body: () async throws -> T) async throws -> T {
    let access = forWriting ? DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE) : DWORD(GENERIC_READ)
    let handle = file.path.replacingOccurrences(of: "/", with: "\\").withCString(encodedAs: UTF16.self) {
        CreateFileW($0, access, DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
    }
    guard let handle, handle != INVALID_HANDLE_VALUE else { throw CocoaError(.fileReadUnknown) }
    defer { _ = CloseHandle(handle) }
    return try await body()
}

/// Runs `body` while BeepBar cannot read `file`.
func whileUnreadable<T>(_ file: URL, _ body: () async throws -> T) async throws -> T {
    try await whileOpenElsewhere(file, forWriting: true, body)
}
#else
let onWindows = false

/// Whether new files can be made in `folder`, which stays readable either way.
func setWritable(_ folder: URL, _ writable: Bool) throws {
    try FileManager.default.setAttributes([.posixPermissions: writable ? 0o755 : 0o555], ofItemAtPath: folder.path)
}

/// Runs `body` while BeepBar cannot read `file`.
func whileUnreadable<T>(_ file: URL, _ body: () async throws -> T) async throws -> T {
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
    return try await body()
}
#endif
