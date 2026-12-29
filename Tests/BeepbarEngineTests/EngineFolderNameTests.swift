import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// Course folder names per platform (#464): macOS keeps what 4.0.2 accepts, Windows its stricter rule.
@Suite(.timeLimit(.minutes(1)))
struct EngineFolderNameTests {
#if !os(Windows)
    private let engines = EngineCoursesTests()

    /// Course 2 with a folder on disk holding one file, recorded as a run would have left it.
    private func install(folder: String = "Appunti") async throws -> EngineCoursesTests.Install {
        let install = try await EngineCoursesTests.Install.make()
        let directory = install.root.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("local".utf8).write(to: directory.appendingPathComponent("note.txt"))
        let identity = try await FileStore(root: install.root).ensureTopLevelDirectory(folder).identity
        try await install.database.upsertScope(SyncScope(
            rootID: install.rootID, courseID: 2, displayName: "Fisica", localFolder: folder, enabled: false, managedDirectory: identity))
        install.api.answer("A", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        return install
    }

    private func rename(_ engine: BeepbarEngine, _ recorder: EventRecorder, to name: String) async {
        let before = engine.snapshot().generation
        #expect(engine.submit(.renameCourseFolder(id: 2, name: name)) == .ok, "refused \(name.debugDescription)")
        await engines.until(engine, recorder) { $0.generation > before && $0.courses.renamingCourseID == nil }
    }

    private func savedFolder(_ install: EngineCoursesTests.Install) async throws -> String? {
        try await install.database.scope(rootID: install.rootID, courseID: 2)?.localFolder
    }

    private func folder(_ engine: BeepbarEngine) -> String? { engine.snapshot().courses.courses.first { $0.id == 2 }?.folder }

    @Test(arguments: [
        ("  Analisi 1  ", "Analisi 1"), (#"Analisi <1>: "A" | B? *"#, #"Analisi <1>: "A" | B? *"#),
        (#"Analisi\1"#, #"Analisi\1"#), ("Analisi.", "Analisi."), ("CON", "CON"), (".analisi", ".analisi"),
    ])
    func theNames402AcceptsAreAccepted(_ typed: String, _ stored: String) async throws {
        let install = try await install()
        defer { install.remove() }
        let (engine, recorder) = await engines.launch(install)
        await engines.refreshed(engine, recorder)

        await rename(engine, recorder, to: typed)

        #expect(engine.snapshot().courses.renameErrors[2] == nil)
        #expect(folder(engine) == stored)
        #expect(try await savedFolder(install) == stored)
        #expect(try Data(contentsOf: install.root.appendingPathComponent(stored).appendingPathComponent("note.txt")) == Data("local".utf8))
    }

    /// A folder already named so keeps its name through a refresh, is what a run syncs into, and can be renamed.
    @Test(arguments: ["CON", "Analisi.", "Domande?"])
    func anExistingFolderWithSuchANameKeepsWorking(_ name: String) async throws {
        let install = try await install(folder: name)
        defer { install.remove() }
        let (engine, recorder) = await engines.launch(install)
        await engines.refreshed(engine, recorder)
        #expect(folder(engine) == name)
        #expect(try await savedFolder(install) == name)

        await rename(engine, recorder, to: "Fisica nuova")

        #expect(engine.snapshot().courses.renameErrors[2] == nil)
        #expect(try await savedFolder(install) == "Fisica nuova")
    }

    /// Never out of the root, and never recorded: with the folder on disk or with none yet (where the
    /// renamer only writes the record).
    @Test(arguments: ["a/b", "../fuori", "/fuori", ".", "..", "a\u{0}b"], [true, false])
    func aPathIsNeverAFolderName(_ name: String, onDisk: Bool) async throws {
        let install = try await install()
        defer { install.remove() }
        if !onDisk { try FileManager.default.removeItem(at: install.root.appendingPathComponent("Appunti")) }
        let (engine, recorder) = await engines.launch(install)
        await engines.refreshed(engine, recorder)

        await rename(engine, recorder, to: name)

        #expect(engine.snapshot().courses.renameErrors[2] == CourseMessages.renameFailed)
        #expect(folder(engine) == "Appunti")
        #expect(try await savedFolder(install) == "Appunti")
        #expect(!engine.snapshot().courses.recoveryBlocked)
        #expect(FileManager.default.fileExists(atPath: install.root.appendingPathComponent("Appunti/note.txt").path) == onDisk)
    }

    @Test func aDismissedRenameErrorGoesAway() async throws {
        let install = try await install()
        defer { install.remove() }
        let (engine, recorder) = await engines.launch(install)
        await engines.refreshed(engine, recorder)
        await rename(engine, recorder, to: "a/b")
        #expect(engine.snapshot().courses.renameErrors[2] == CourseMessages.renameFailed)

        #expect(engine.submit(.clearRenameError(id: 0)) == .invalidArgument)
        #expect(engine.submit(.clearRenameError(id: 2)) == .ok)
        await engines.until(engine, recorder) { $0.courses.renameErrors[2] == nil }
        #expect(folder(engine) == "Appunti")
    }

    @Test(arguments: ["", "   ", ".beepbar", " .BeepBar-backup "])
    func emptyAndReservedNamesAreInvalid(_ name: String) async throws {
        let install = try await install()
        defer { install.remove() }
        let (engine, recorder) = await engines.launch(install)
        await engines.refreshed(engine, recorder)
        #expect(engine.submit(.renameCourseFolder(id: 2, name: name)) == .invalidArgument)
    }
#endif
}
