import Foundation
import Testing

/// The exported C symbols, listed in `windows/headless-smoke/symbols.txt`. The header, the `@_cdecl` exports and
/// the list change together: adding, renaming or removing one without the others fails here.
struct CABISymbolsTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test func theHeaderAndTheExportsMatchTheSymbolList() throws {
        let listed = try Self.lines("windows/headless-smoke/symbols.txt").filter { !$0.isEmpty }
        let declared = try Self.lines("Sources/BeepbarHeadless/include/BeepbarHeadless.h").compactMap { line in
            line.firstMatch(of: #/^[A-Za-z_][A-Za-z0-9_ ]*[ *](beepbar_[a-z0-9_]+)\(/#).map { String($0.1) }
        }
        let folder = Self.root.appendingPathComponent("Sources/BeepbarHeadlessSwift")
        let exported = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasSuffix(".swift") }
            .flatMap { try Self.lines("Sources/BeepbarHeadlessSwift/\($0)") }
            .compactMap { line in line.firstMatch(of: #/^@_cdecl\("([^"]+)"\)/#).map { String($0.1) } }
            // Debug-only loopback hooks of the C smoke: no release build exports them.
            .filter { !$0.hasPrefix("beepbar_test_") }

        #expect(listed == listed.sorted(), "keep symbols.txt sorted")
        #expect(declared.sorted() == listed)
        #expect(exported.sorted() == listed)
    }

    private static func lines(_ path: String) throws -> [String] {
        // `isNewline` also splits the CRLF of a Windows checkout.
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
    }
}
