#if os(Windows)
@testable import BeepbarEngine
import Foundation
import Testing
import WinSDK

// A file of its own: `WinSDK` has another `UUID`.
@Suite(.timeLimit(.minutes(1)))
struct EngineRecycleBinTests {
    /// The acceptance of #460: through the shell, into this user's Recycle Bin.
    @Test func trashGoesToTheWindowsRecycleBin() async throws {
        let f = try await EngineMaterialsTests.Fixture.make(systemTrash: true)
        defer { f.remove() }
        let marker = "beepbar-recycle-\(Foundation.UUID().uuidString)"
        try f.write(marker)
        await f.change(.trash)
        #expect(f.materials.problem == nil && f.files.map(\.state) == [.excluded])
        let bin = f.h.install.root.withUnsafeFileSystemRepresentation { String(cString: $0!).prefix(3) } + "$Recycle.Bin\\" + (try Self.currentUserSID())
        let recycled = try FileManager.default.contentsOfDirectory(atPath: bin).map { bin + "\\" + $0 }
            .filter { $0.contains("$R") && (try? String(contentsOfFile: $0, encoding: .utf8)) == marker }
        #expect(recycled.count == 1)
        for item in recycled { try? FileManager.default.removeItem(atPath: item) }
    }

    /// The name of the user's folder in the Recycle Bin (as `WindowsReplacementTrashTests`, #497).
    private static func currentUserSID() throws -> String {
        var token: HANDLE?
        try #require(OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token))
        defer { CloseHandle(token) }
        var size: DWORD = 0
        _ = GetTokenInformation(token, TokenUser, nil, 0, &size)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<TOKEN_USER>.alignment)
        defer { buffer.deallocate() }
        try #require(GetTokenInformation(token, TokenUser, buffer, size, &size))
        var string: LPWSTR?
        try #require(ConvertSidToStringSidW(buffer.assumingMemoryBound(to: TOKEN_USER.self).pointee.User.Sid, &string))
        defer { LocalFree(string) }
        return String(decodingCString: string!, as: UTF16.self)
    }
}
#endif
