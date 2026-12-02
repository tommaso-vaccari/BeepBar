#if os(Windows)
import Foundation
import Testing
@testable import BeepbarCore

struct WindowsFileStoreTests {
    /// Until NTFS support lands, even a valid root must be rejected before staging or trash can touch it.
    @Test func unsupportedRootPreservesExistingContents() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let document = root.appendingPathComponent("edited.txt")
        let localEdit = Data("unpublished local work".utf8)
        try localEdit.write(to: document)

        #expect(throws: FileStoreError.unsupported) { _ = try FileStore(root: root) }
        #expect(throws: FileStoreError.unsupported) { try FileStore.defaultTrash(document) }
        #expect(try fm.contentsOfDirectory(atPath: root.path) == ["edited.txt"])
        #expect(try Data(contentsOf: document) == localEdit)
    }
}
#endif
