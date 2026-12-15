#if os(Windows)
import Foundation
#endif
import Testing
@testable import BeepbarCore

struct RelativePathTests {
    @Test func acceptsNestedUnicodePath() throws {
        #expect(try RelativePath("Analisi/Lezione è.pdf").value == "Analisi/Lezione è.pdf")
    }

    @Test func rejectsUnsafePaths() {
        for value in ["", "/tmp/file", "../file", "Course/../file", "Course//file", "./file", ".beepbar/state.sqlite"] {
            #expect(throws: RelativePathError.invalid) { try RelativePath(value) }
        }
    }

    @Test func rejectsTheReservedNamespaceRegardlessOfCase() {
        for value in [".BEEPBAR", ".BEEPBAR/state.sqlite", ".Beepbar/staging/x.partial", ".BeePbAr/conflicts/a/b.pdf"] {
            #expect(throws: RelativePathError.invalid) { try RelativePath(value) }
        }
    }

    @Test func comparisonKeyMatchesWhatTheDiskTreatsAsOneFile() throws {
        let composed = try RelativePath("Analisi/Lezione \u{E8}.pdf")
        let decomposed = try RelativePath("ANALISI/lezione e\u{300}.PDF")
        #expect(composed.comparisonKey == decomposed.comparisonKey)
        #expect(composed.comparisonKey != (try RelativePath("Analisi/Lezione e.pdf")).comparisonKey)
        #expect(PathKey.of("Tesi-Di-Laurea") == PathKey.of("tesi-di-laurea"))
        #expect(PathKey.of("Tesi di laurea") != PathKey.of("tesi-di-laurea"))
    }

    @Test func reservedNamespaceChecksShareTheSameKey() {
        #expect(ReservedNamespace.isReservedComponent(".BEEPBAR"))
        #expect(ReservedNamespace.isReservedTopLevelName(".BeepBar-old"))
        #expect(!ReservedNamespace.isReservedComponent("beepbar"))
    }
    #if os(Windows)
    /// Names that Win32 reinterprets must never reach filesystem operations.
    @Test(arguments: [
        "Course/notes.pdf:stream", #"Course\notes.pdf"#, "Course/notes. ", "Course./notes",
        "Course/NuL.txt", "Course/COM¹.txt", "Course/LPT9 .txt", "Course/CONOUT$",
        "Course/NUL.\u{FE0F}txt", "Course/question?.txt", "Course/line\nfeed.txt",
    ])
    func rejectsWindowsAliasesAndInvalidCharacters(_ value: String) {
        #expect(throws: RelativePathError.invalid) { try RelativePath(value) }
    }

    /// Drive-independent relative paths may exceed MAX_PATH if their components fit NTFS.
    @Test func acceptsLongWindowsPathsWithValidComponents() throws {
        let directory = String(repeating: "a", count: 255)
        let path = "\(directory)/\(directory)/COM10.pdf"
        #expect(try RelativePath(path).value == path)
        #expect(throws: RelativePathError.invalid) { try RelativePath(directory + "a") }
    }

    /// Decoding cannot bypass validation, and valid internal paths keep their persisted format.
    @Test func validatesDecodedWindowsPaths() throws {
        let decoder = JSONDecoder()
        let invalid = Data(#"{"value":"Course/notes.pdf:stream"}"#.utf8)
        #expect(throws: RelativePathError.invalid) { try decoder.decode(RelativePath.self, from: invalid) }

        let staging = try RelativePath(internal: ".beepbar/staging/item.partial")
        let data = try JSONEncoder().encode(staging)
        #expect(try decoder.decode(RelativePath.self, from: data) == staging)
    }
    #endif

}
