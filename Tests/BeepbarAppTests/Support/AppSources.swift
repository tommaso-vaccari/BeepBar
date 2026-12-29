import Foundation
import Testing

/// Every Swift file of the app target, in all its folders. The source guards scan these: the walk
/// must be recursive, and an empty or partial one fails here so that no guard passes on nothing.
func appSwiftSources() throws -> [URL] {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/BeepbarApp")
    let walk = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
    let files = walk.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    let names = Set(files.map { $0.pathComponents.suffix(2).joined(separator: "/") })
    try #require(files.count > 100 && names.isSuperset(of: ["App/BeepbarApp.swift", "Account/CredentialStorage.swift", "Components/ComponentControls.swift"]),
                 "the walk of Sources/BeepbarApp missed files: the source guard can't run")
    return files
}
