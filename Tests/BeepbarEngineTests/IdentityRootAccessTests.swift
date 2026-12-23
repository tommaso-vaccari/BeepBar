@testable import BeepbarEngine
import Foundation
import Testing

struct IdentityRootAccessTests {
    @Test func theIdentityAdapterKeepsAnAbsolutePathAndNormalizesOnWindows() async throws {
#if os(Windows)
        let access = IdentityRootAccess()
        #expect(try await access.resolve(pickedPath: "C:/Users/x/BeepBar/").path == "C:\\Users\\x\\BeepBar", "separators normalized, trailing one trimmed")
        #expect(try await access.resolve(pickedPath: "C:\\Users\\x\\.\\BeepBar\\..\\Papers").path == "C:\\Users\\x\\Papers")
        #expect(try await access.resolve(pickedPath: "C:\\").path == "C:\\", "a drive root keeps its separator")
        #expect(try await access.resolve(pickedPath: "C:\\Users\\X\\BeepBar").path == "C:\\Users\\X\\BeepBar", "case is kept")
        #expect(try await access.resolve(pickedPath: "\\\\server\\share\\x\\").path == "\\\\server\\share\\x")
        #expect(try await access.resolve(pickedPath: "C:\\Users\\x").legacyPath == nil)
#else
        #expect(try await IdentityRootAccess().resolve(pickedPath: "/tmp/x").path == "/tmp/x")
#endif
    }

#if os(Windows)
    @Test func aFolderOnNTFSIsAcceptedAndAMissingOneIsLeftToTheEngine() {
        #expect(RootRefusal.of(path: FileManager.default.temporaryDirectory.path) == nil)
        #expect(RootRefusal.of(path: "Z:\\missing\\folder") == nil)
    }

    @Test(arguments: RootRefusal.allCases)
    func aRefusedFolderIsNotResolved(_ refusal: RootRefusal) async {
        await #expect(throws: refusal) {
            try await IdentityRootAccess(refusal: { $0 == "E:\\Corsi" ? refusal : nil }).resolve(pickedPath: "E:/Corsi/")
        }
    }
#endif
}
