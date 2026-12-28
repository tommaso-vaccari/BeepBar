import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Darwin)
import Darwin
#elseif os(Windows)
import ucrt
#endif
import Testing
@testable import BeepbarCore

struct MaterialExporterTests {
    // MARK: Downloading

    @Test func downloadsIntoSanitisedFoldersAndRecordsNoToken() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let report = try await fixture.export([fixture.file("a", "alpha", path: ["Analisi: 2", "Esami", "tema.pdf"])])

        #expect(report.results.map(\.status) == [.downloaded])
        #expect(report.results[0].path == "Analisi_ 2/Esami/tema.pdf")
        #expect(report.bytesToDownload == 5)
        #expect(report.manifestSaved)
        #expect(try fixture.read("Analisi_ 2/Esami/tema.pdf") == "alpha")
        #expect(fixture.stageFiles.isEmpty)
        #expect(!(try fixture.read(ExportManifest.filename)).contains(Fixture.token))
        #expect(!String(describing: report).contains(Fixture.token))
    }

    @Test func numbersTakenNamesAndNeverReplacesWhatIsThere() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("mine", at: "Course/notes.txt")
        try FileManager.default.createDirectory(
            at: fixture.folder.appending(path: "Course/notes (1).txt"), withIntermediateDirectories: true)

        let report = try await fixture.export(
            [fixture.file("a", "first", path: ["Course", "notes.txt"]), fixture.file("b", "second", path: ["Course", "notes.txt"])],
            concurrency: 1)

        #expect(report.results.map(\.path) == ["Course/notes (2).txt", "Course/notes (3).txt"])
        #expect(try fixture.read("Course/notes.txt") == "mine")
        #expect(try fixture.read("Course/notes (2).txt") == "first")
        #expect(try fixture.read("Course/notes (3).txt") == "second")
    }

    @Test func skipsAnUnchangedFileAndDownloadsBesideAModifiedOrUpdatedOne() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = fixture.file("a", "remote")
        _ = try await fixture.export([file])

        let again = try await fixture.export([file])
        #expect(again.results.map(\.status) == [.alreadyPresent])
        #expect(again.results[0].path == "Course/a.txt")
        #expect(again.bytesToDownload == 0)
        #expect(fixture.requests.count == 1)

        try fixture.write("annotated", at: "Course/a.txt")
        let afterEdit = try await fixture.export([file])
        #expect(afterEdit.results[0].path == "Course/a (1).txt")
        #expect(try fixture.read("Course/a.txt") == "annotated")

        let updated = fixture.file("a", "newer", revision: "2")
        let afterUpdate = try await fixture.export([updated])
        #expect(afterUpdate.results[0].path == "Course/a (2).txt")
        #expect(try fixture.read("Course/a (1).txt") == "remote")
    }

    @Test(arguments: ["{not json", #"{"version":9,"entries":[]}"#,
                      #"{"version":1,"entries":[{"identity":"a","revision":"1","path":"../outside","sha256":"x"}]}"#])
    func aBadManifestNeverFailsOrOverwrites(_ manifest: String) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("kept", at: "Course/a.txt")
        try fixture.write(manifest, at: ExportManifest.filename)

        let report = try await fixture.export([fixture.file("a", "remote")])

        #expect(report.results.map(\.status) == [.downloaded])
        #expect(report.results[0].path == "Course/a (1).txt")
        #expect(report.manifestSaved)
        #expect(try fixture.read("Course/a.txt") == "kept")
        #expect(ExportManifest.load(from: fixture.folder).entry(for: "a")?.path == "Course/a (1).txt")
    }

    @Test func oneRequestedTwiceIsOneResult() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = fixture.file("a", "once")
        let report = try await fixture.export([file, file])
        #expect(report.results.count == 1)
        #expect(fixture.requests.count == 1)
    }

    // MARK: Failures

    @Test func aDiskErrorFailsOnlyItsFileAndLeavesNoStage() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        // The write stores nothing for the body that starts with "B".
        let downloader = fixture.downloader(writeStage: { fd, bytes, count in
            bytes.load(as: UInt8.self) == UInt8(ascii: "B") ? 0 : posixWrite(fd, bytes, count)
        })
        let report = try await fixture.export(
            [fixture.file("a", "Broken"), fixture.file("b", "fine")], downloader: downloader)

        #expect(report.results.map(\.status) == [.failed(.disk), .downloaded])
        #expect(!fixture.exists("Course/a.txt"))
        #expect(fixture.stageFiles.isEmpty)
    }

    @Test func aFileWhereAFolderShouldBeFailsOnlyItsFile() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("a file", at: "Blocked")

        let report = try await fixture.export(
            [fixture.file("a", "one", path: ["Blocked", "a.txt"]), fixture.file("b", "two")])

        #expect(report.results.map(\.status) == [.failed(.disk), .downloaded])
        #expect(try fixture.read("Blocked") == "a file")
        #expect(fixture.stageFiles.isEmpty)
    }

    @Test func serverAndInputFailuresAreReportedPerFile() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let missing = MaterialExportFile(identity: "none", revision: "1", downloadURL: nil, size: 1, pathComponents: ["x.txt"])
        let negative = MaterialExportFile(identity: "negative", revision: "1", downloadURL: fixture.url("n"), size: -1, pathComponents: ["y.txt"])
        let foreign = MaterialExportFile(identity: "foreign", revision: "1", downloadURL: URL(string: "https://example.org/pluginfile.php/f")!, size: 1, pathComponents: ["z.txt"])
        let gone = MaterialExportFile(identity: "gone", revision: "1", downloadURL: fixture.url("gone"), size: 1, pathComponents: ["g.txt"])
        let nameless = MaterialExportFile(identity: "nameless", revision: "1", downloadURL: fixture.url("e"), size: 1, pathComponents: [])

        let report = try await fixture.export([missing, negative, foreign, gone, nameless, fixture.file("a", "ok")])

        #expect(report.results.map(\.status) == [
            .failed(.missingURL), .failed(.invalidSize), .failed(.unsafeURL), .failed(.server(404)),
            .failed(.invalidName), .downloaded,
        ])
        #expect(fixture.stageFiles.isEmpty)
    }

    @Test func aFailureBetweenDownloadAndInstallDiscardsTheStage() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let report = try await fixture.export([fixture.file("a", "body")], beforeInstall: { _ in throw CocoaError(.fileWriteOutOfSpace) })

        #expect(report.results.map(\.status) == [.failed(.disk)])
        #expect(!fixture.exists("Course/a.txt"))
        #expect(fixture.stageFiles.isEmpty)
    }

    /// What a crash between staging and install leaves: the stage and a manifest temporary.
    @Test func theNextRunRemovesWhatACrashLeft() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.folder, withIntermediateDirectories: true)
        let store = try FileStore(root: fixture.folder)
        let stage = try await store.createStage()
        try await store.write(Data("half".utf8), to: stage)
        try fixture.write("half a manifest", at: ".beepbar-export-crashed.tmp")

        let report = try await fixture.export([fixture.file("a", "whole")])

        #expect(report.results.map(\.status) == [.downloaded])
        #expect(try fixture.read("Course/a.txt") == "whole")
        #expect(fixture.stageFiles.isEmpty)
        #expect(!fixture.exists(".beepbar-export-crashed.tmp"))
    }

    /// Two downloads run at once: one completes and frees a slot, the next two never answer, and
    /// the last is never started. Cancelling then leaves only the completed file.
    @Test func cancellationKeepsCompletedFilesAndNoPartialOne() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let downloader = RemoteDownloader(transport: FixtureHTTPTransport(StalledResponse.self))
        let exporter = fixture.exporter(downloader: downloader, limits: MaterialExportLimits(concurrentDownloads: 2))
        let files = ["done", "stall-1", "stall-2", "never"].map { fixture.file($0, "body") }
        let syncRoot = fixture.syncRoot
        let task = Task { try await exporter.export(files, syncRoots: [syncRoot], token: Fixture.token) }
        var stalled = StalledResponse.started.stream.makeAsyncIterator()
        var names: Set<String> = []
        for _ in 0..<2 {
            if let name = await stalled.next() { names.insert(name) }
        }
        #expect(names == ["stall-1", "stall-2"])

        task.cancel()
        let report = try await task.value

        #expect(report.results.map(\.status) == [.downloaded, .cancelled, .cancelled, .cancelled])
        #expect(try fixture.read("Course/done.txt") == "body")
        #expect(!fixture.exists("Course/stall-1.txt"))
        #expect(fixture.stageFiles.isEmpty)
    }

    /// #942: what was downloaded stays, and the files after the refusal are not asked for.
    @Test func aThrottleStopsTheExportAndAsksForNothingElse() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let files = ["a", "b", "c", "d"].map { fixture.file($0, "body") }
        fixture.requests.refuse("b")

        let report = try await fixture.export(files, concurrency: 1)

        let refused = MaterialExportStatus.failed(.server(429))
        #expect(report.results.map(\.status) == [.downloaded, refused, refused, refused])
        #expect(fixture.requests.count == 2)
        #expect(try fixture.read("Course/a.txt") == "body")
        #expect(fixture.stageFiles.isEmpty)
    }

    // MARK: Mark of origin

#if os(macOS) || os(Windows)
    @Test func downloadedFilesAreMarkedAsFromTheInternetWithoutTheirAddress() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try await fixture.export([fixture.file("a", "body")])
        let file = fixture.folder.appending(path: "Course/a.txt")

        let mark = try #require(originMark(of: file))
#if os(macOS)
        // `flags;time;agent;uuid`. The flags are what make Gatekeeper ask; the agent name is BeepBar's
        // request and macOS may leave it empty (27.3 does for this test process), so it is not asserted.
        let fields = mark.split(separator: ";", omittingEmptySubsequences: false)
        #expect(fields.count == 4 && UInt16(fields.first ?? "", radix: 16).map { $0 != 0 } == true, "\(mark)")
#else
        #expect(mark == "[ZoneTransfer]\r\nZoneId=3\r\n")
#endif
        #expect(!mark.contains(Fixture.token))
        #expect(!mark.contains("pluginfile"))
        #expect(try fixture.read("Course/a.txt") == "body")
    }
#endif

    @Test func theMarkGoesOnTheStageBeforeTheFileHasItsName() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let marked = Marked()
        let final = fixture.folder.appending(path: "Course/a.txt").path
        let report = try await fixture.export([fixture.file("a", "body")], mark: { url in
            marked.add(url.path, staged: FileManager.default.fileExists(atPath: url.path)
                && !FileManager.default.fileExists(atPath: final))
        })

        #expect(report.results.map(\.status) == [.downloaded])
        #expect(marked.paths.count == 1)
        #expect(marked.paths.allSatisfy { $0.hasSuffix(".partial") })
        #expect(marked.allStaged)
    }

    /// FAT, exFAT and some network volumes cannot hold the mark.
    @Test func aVolumeThatCannotHoldTheMarkStillGetsTheFile() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let report = try await fixture.export([fixture.file("a", "body")], mark: { _ in throw CocoaError(.featureUnsupported) })

        #expect(report.results.map(\.status) == [.downloaded])
        #expect(try fixture.read("Course/a.txt") == "body")
        #expect(fixture.stageFiles.isEmpty)
    }

    // MARK: Dry run and limits

    @Test func dryRunPlansWithoutTouchingAnything() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let files = [fixture.file("a", "12345"), fixture.file("b", "678", path: ["Course", "a.txt"])]

        let report = try await fixture.export(files, dryRun: true)

        #expect(report.results.map(\.status) == [.planned, .planned])
        #expect(report.results.map(\.path) == ["Course/a.txt", "Course/a (1).txt"])
        #expect(report.bytesToDownload == 8)
        #expect(report.exceededLimit == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.folder.path))
        #expect(fixture.requests.count == 0)
    }

    @Test func limitsRefuseTheWholeRunAndADryRunNamesThem() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let files = [fixture.file("a", "12345"), fixture.file("b", "678")]
        let cases: [(MaterialExportLimits, MaterialExportLimit)] = [
            (MaterialExportLimits(maximumFiles: 1), .files(requested: 2, maximum: 1)),
            (MaterialExportLimits(maximumBytes: 7), .bytes(requested: 8, maximum: 7)),
        ]
        for (limits, limit) in cases {
            await #expect(throws: MaterialExportError.limitExceeded(limit)) {
                try await fixture.export(files, limits: limits)
            }
            let plan = try await fixture.export(files, limits: limits, dryRun: true)
            #expect(plan.exceededLimit == limit)
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.folder.path))
        #expect(fixture.requests.count == 0)
    }

    @Test func filesAlreadyPresentDoNotCountTowardsTheByteLimit() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try await fixture.export([fixture.file("a", "12345")])
        let report = try await fixture.export(
            [fixture.file("a", "12345"), fixture.file("b", "678")], limits: MaterialExportLimits(maximumBytes: 3))
        #expect(report.results.map(\.status) == [.alreadyPresent, .downloaded])
    }

    // MARK: Destination

    @Test func refusesADestinationThatOverlapsTheSyncRoot() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let root = fixture.syncRoot
        func expect(_ error: ExportDestinationError, _ destination: URL, sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(throws: error, sourceLocation: sourceLocation) {
                try ExportDestinationPolicy.validate(destination, syncRoots: [root])
            }
        }
        expect(.insideSyncRoot, root)
        expect(.insideSyncRoot, root.appending(path: "not/yet/there"))
        expect(.containsSyncRoot, fixture.base)
        expect(.unverifiable, fixture.base.appending(path: "export/../sync"))
        // A sibling whose name only starts like the root's is not inside it.
        #expect(throws: Never.self) { try ExportDestinationPolicy.validate(fixture.base.appending(path: "sync-2"), syncRoots: [root]) }
        // Another spelling of the same folder, on volumes that ignore case.
        let alias = fixture.base.appending(path: "SYNC")
        if FileManager.default.fileExists(atPath: alias.path) { expect(.insideSyncRoot, alias.appending(path: "new")) }
    }

    @Test func refusesWhenTheSyncRootCannotBeExamined() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(throws: ExportDestinationError.unverifiable) {
            try ExportDestinationPolicy.validate(fixture.folder, syncRoots: [fixture.base.appending(path: "unplugged")])
        }
    }

    @Test func resolvesLinksBeforeComparing() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let link = fixture.base.appending(path: "link")
        try fixture.link(link, to: fixture.syncRoot)
        for destination in [link, link.appending(path: "new")] {
            #expect(throws: ExportDestinationError.insideSyncRoot) {
                try ExportDestinationPolicy.validate(destination, syncRoots: [fixture.syncRoot])
            }
        }
        // The root given through the link is still the same folder.
        #expect(throws: ExportDestinationError.containsSyncRoot) {
            try ExportDestinationPolicy.validate(fixture.base, syncRoots: [link])
        }
        try FileManager.default.removeItem(at: fixture.syncRoot)
        #expect(throws: ExportDestinationError.unverifiable) {
            try ExportDestinationPolicy.validate(link.appending(path: "new"), syncRoots: [])
        }
    }

    @Test func refusesToExportIntoTheSyncRootWithoutWriting() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let exporter = MaterialExporter(folder: fixture.syncRoot.appending(path: "export"), downloader: fixture.downloader())
        await #expect(throws: MaterialExportError.destination(.insideSyncRoot)) {
            try await exporter.export([fixture.file("a", "x")], syncRoots: [fixture.syncRoot], token: Fixture.token)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.syncRoot.path).isEmpty)
    }

    @Test func aLinkInsideTheExportFolderIsNotFollowedIntoTheSyncRoot() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.folder, withIntermediateDirectories: true)
        try fixture.link(fixture.folder.appending(path: "Course"), to: fixture.syncRoot)

        let report = try await fixture.export([fixture.file("a", "x")])

        #expect(report.results.map(\.status) == [.failed(.disk)])
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.syncRoot.path).isEmpty)
        #expect(fixture.stageFiles.isEmpty)
    }

    // MARK: Names

    @Test func namesFromTheSiteCannotTraverseHideOrGrow() throws {
        let hostile = try #require(MaterialExporter.destination(
            for: ["..", "a/b\\c", ".beepbar", ".beepbar-export.json"]))
        #expect(hostile.components.count == 4)
        #expect(hostile.components.allSatisfy { !$0.hasPrefix(".") && !$0.contains("\\") })

        let long = try #require(MaterialExporter.destination(for: [String(repeating: "à", count: 300) + ".pdf"]))
        #expect(long.value.hasSuffix(".pdf"))
        #expect(long.value.utf8.count <= 117)

        let spoofed = try #require(MaterialExporter.destination(for: ["esame\u{202E}fdp.exe"]))
        #expect(spoofed.value == "esame_fdp.exe")

        #expect(MaterialExporter.destination(for: []) == nil)
        #expect(MaterialExporter.destination(for: Array(repeating: "d", count: 17)) == nil)
#if os(Windows)
        #expect(MaterialExporter.destination(for: ["CON", "NUL.txt"])?.value == "_CON/_NUL.txt")
#endif
    }
}

#if os(macOS)
private func originMark(of file: URL) -> String? {
    var buffer = [UInt8](repeating: 0, count: 1_024)
    let length = getxattr(file.path, "com.apple.quarantine", &buffer, buffer.count, 0, XATTR_NOFOLLOW)
    return length > 0 ? String(decoding: buffer.prefix(length), as: UTF8.self) : nil
}
#elseif os(Windows)
private func originMark(of file: URL) -> String? {
    let path = file.withUnsafeFileSystemRepresentation { String(cString: $0!) }
    var opened: UnsafeMutablePointer<FILE>?
    guard fopen_s(&opened, path + ":Zone.Identifier", "rb") == 0, let stream = opened else { return nil }
    defer { fclose(stream) }
    var buffer = [UInt8](repeating: 0, count: 1_024)
    let length = fread(&buffer, 1, buffer.count, stream)
    return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
}
#endif

private final class Marked: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(path: String, staged: Bool)] = []

    func add(_ path: String, staged: Bool) { lock.withLock { entries.append((path, staged)) } }
    var paths: [String] { lock.withLock { entries.map(\.path) } }
    var allStaged: Bool { lock.withLock { entries.allSatisfy(\.staged) } }
}

/// A temporary folder holding a sync root and an export folder, and a server that answers each
/// file's URL with its body.
private struct Fixture {
    static let token = "secret-token"
    let base: URL
    let syncRoot: URL
    let folder: URL
    let requests = Requests()

    init() throws {
        base = FileManager.default.temporaryDirectory.appending(path: "export-\(UUID().uuidString)")
        syncRoot = base.appending(path: "sync")
        folder = base.appending(path: "export")
        try FileManager.default.createDirectory(at: syncRoot, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: base) }

    func url(_ name: String) -> URL {
        URL(string: "https://webeep.polimi.it/webservice/pluginfile.php/1/\(name)")!
    }

    func file(_ identity: String, _ body: String, revision: String = "1", path: [String]? = nil) -> MaterialExportFile {
        requests.serve(identity, body)
        return MaterialExportFile(identity: identity, revision: revision, downloadURL: url(identity),
                                  size: Int64(body.utf8.count), pathComponents: path ?? ["Course", "\(identity).txt"])
    }

    func downloader(writeStage: (@Sendable (Int32, UnsafeRawPointer, Int) -> Int)? = nil) -> RemoteDownloader {
        let requests = requests
        let transport = FixtureHTTPTransport { request in
            let body = requests.answer(request.url!.lastPathComponent)
            let status = requests.isRefused(request.url!.lastPathComponent) ? 429 : body == nil ? 404 : 200
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (response, Data((body ?? "").utf8))
        }
        guard let writeStage else { return RemoteDownloader(transport: transport) }
        return RemoteDownloader(transport: transport, writeStage: writeStage)
    }

    func exporter(downloader: RemoteDownloader, limits: MaterialExportLimits,
                  beforeInstall: (@Sendable (RelativePath) throws -> Void)? = nil,
                  mark: (@Sendable (URL) throws -> Void)? = nil) -> MaterialExporter {
        MaterialExporter(folder: folder, downloader: downloader, limits: limits, beforeInstall: beforeInstall,
                         mark: mark ?? { try DownloadOriginMark.apply(to: $0) })
    }

    func export(_ files: [MaterialExportFile], downloader: RemoteDownloader? = nil,
                limits: MaterialExportLimits = MaterialExportLimits(), concurrency: Int? = nil, dryRun: Bool = false,
                beforeInstall: (@Sendable (RelativePath) throws -> Void)? = nil,
                mark: (@Sendable (URL) throws -> Void)? = nil) async throws -> MaterialExportReport {
        var limits = limits
        if let concurrency { limits.concurrentDownloads = concurrency }
        return try await exporter(downloader: downloader ?? self.downloader(), limits: limits,
                                  beforeInstall: beforeInstall, mark: mark)
            .export(files, syncRoots: [syncRoot], token: Self.token, dryRun: dryRun)
    }

    func write(_ contents: String, at path: String) throws {
        let url = folder.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    func read(_ path: String) throws -> String {
        String(decoding: try Data(contentsOf: folder.appending(path: path)), as: UTF8.self)
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appending(path: path).path)
    }

    var stageFiles: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.appending(path: ".beepbar/staging").path)) ?? []
    }

    /// A symbolic link; on Windows a junction, which needs no privilege.
    func link(_ link: URL, to target: URL) throws {
#if os(Windows)
        func native(_ url: URL) -> String {
            url.withUnsafeFileSystemRepresentation { String(cString: $0!) }.replacingOccurrences(of: "/", with: "\\")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "C:\\Windows\\System32\\cmd.exe")
        process.arguments = ["/c", "mklink", "/J", native(link), native(target)]
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
#else
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
#endif
    }
}

private final class Requests: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [String: String] = [:]
    private var answered = 0

    private var refused: Set<String> = []
    var count: Int { lock.withLock { answered } }
    func refuse(_ name: String) { lock.withLock { _ = refused.insert(name) } }
    func isRefused(_ name: String) -> Bool { lock.withLock { refused.contains(name) } }
    func serve(_ name: String, _ body: String) { lock.withLock { bodies[name] = body } }
    func answer(_ name: String) -> String? {
        lock.withLock {
            answered += 1
            return bodies[name]
        }
    }
}

/// Answers "done" in full; any other file gets part of its body and then silence.
private final class StalledResponse: FixtureHTTPProtocol, @unchecked Sendable {
    static let started = AsyncStream.makeStream(of: String.self)

    override func startLoading() {
        let name = request.url!.lastPathComponent
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        if name == "done" {
            client?.urlProtocol(self, didLoad: Data("body".utf8))
            client?.urlProtocolDidFinishLoading(self)
        } else {
            client?.urlProtocol(self, didLoad: Data("bo".utf8))
            Self.started.continuation.yield(name)
        }
    }
}
