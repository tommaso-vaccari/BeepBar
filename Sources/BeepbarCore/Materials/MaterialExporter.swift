import Foundation

/// One remote file to copy outside the sync. A value of the exporter's own, so it does not depend
/// on how files are listed or searched.
public struct MaterialExportFile: Sendable, Equatable {
    /// Names this remote file across runs, site included. It is stored in the manifest, so it must
    /// not carry a token or a signed URL.
    public let identity: String
    /// Changes when the remote contents change.
    public let revision: String
    public let downloadURL: URL?
    public let size: Int64
    /// Folders and file name as the site shows them (course, section, ..., file name). Untrusted:
    /// the exporter sanitises every component.
    public let pathComponents: [String]

    public init(identity: String, revision: String, downloadURL: URL?, size: Int64, pathComponents: [String]) {
        self.identity = identity
        self.revision = revision
        self.downloadURL = downloadURL
        self.size = size
        self.pathComponents = pathComponents
    }
}

/// Bounds on one operation.
public struct MaterialExportLimits: Sendable, Equatable {
    public var maximumFiles: Int
    /// Counts only what would be downloaded, not files already present.
    public var maximumBytes: Int64
    public var concurrentDownloads: Int

    public init(maximumFiles: Int = 200, maximumBytes: Int64 = 1_073_741_824, concurrentDownloads: Int = 3) {
        self.maximumFiles = maximumFiles
        self.maximumBytes = maximumBytes
        self.concurrentDownloads = concurrentDownloads
    }
}

/// Why one file failed. Carries no URL, so nothing here can leak a token.
public enum MaterialExportFailure: Sendable, Equatable {
    case invalidName
    case missingURL
    case invalidSize
    case unsafeURL
    case unexpectedRedirect
    case server(Int)
    case network(NetworkFailure)
    case invalidResponse
    case tooLarge
    case disk
    /// The name and every numbered variant of it are taken.
    case noFreeName
}

public enum MaterialExportStatus: Sendable, Equatable {
    case downloaded
    case alreadyPresent
    /// Dry run only: would be downloaded.
    case planned
    case failed(MaterialExportFailure)
    case cancelled
}

public struct MaterialExportResult: Sendable, Equatable {
    public let identity: String
    public let status: MaterialExportStatus
    /// Relative to `MaterialExportReport.folder`, `/` separated. In a dry run, where the file is
    /// expected to go. `nil` when the file has no place (failed, cancelled).
    public let path: String?
    public let size: Int64
}

public enum MaterialExportLimit: Sendable, Equatable {
    case files(requested: Int, maximum: Int)
    case bytes(requested: Int64, maximum: Int64)
}

public struct MaterialExportReport: Sendable, Equatable {
    public let folder: URL
    /// One per distinct identity, in request order.
    public let results: [MaterialExportResult]
    /// Bytes the run set out to download (dry run: would download).
    public let bytesToDownload: Int64
    /// File bytes the network delivered, whether or not they were kept: a transfer cut short counts
    /// what arrived, one that never connected counts nothing.
    public let transferredBytes: Int64
    /// Dry run only: the limit a real run would refuse this request for.
    public let exceededLimit: MaterialExportLimit?
    /// `false` when the de-duplication record could not be written: the files are there, but a
    /// later run may download numbered copies of them.
    public let manifestSaved: Bool
}

public enum MaterialExportError: Error, Sendable, Equatable {
    case destination(ExportDestinationError)
    case limitExceeded(MaterialExportLimit)
    /// Another export is running on this exporter.
    case busy
    /// The export folder could not be created or opened.
    case folderUnavailable
}

/// Downloads remote files into a folder outside the sync. Nothing is recorded in `sync.sqlite`
/// and no existing file is ever replaced: a taken name is numbered.
///
/// One instance per export folder: each run removes the stages a crashed run left there, so two
/// instances writing to one folder at once would delete each other's downloads in progress.
///
/// Each file is marked as downloaded from the internet before it appears under its name
/// (`DownloadOriginMark`). A volume that cannot hold the mark still gets the file.
public actor MaterialExporter {
    private let folder: URL
    private let downloader: RemoteDownloader
    private let limits: MaterialExportLimits
    private let beforeInstall: (@Sendable (RelativePath) throws -> Void)?
    private let mark: @Sendable (URL) throws -> Void
    private var isRunning = false

    /// `mayInstall` is asked right before each downloaded file gets its name. Throwing keeps that file
    /// out; a `CancellationError` reports it as cancelled.
    public init(folder: URL, downloader: RemoteDownloader, limits: MaterialExportLimits = MaterialExportLimits(),
                mayInstall: (@Sendable () throws -> Void)? = nil) {
        var check: (@Sendable (RelativePath) throws -> Void)?
        if let mayInstall { check = { _ in try mayInstall() } }
        self.init(folder: folder, downloader: downloader, limits: limits, beforeInstall: check)
    }

    /// Tests act between a completed download and its install, and replace the mark.
    init(folder: URL, downloader: RemoteDownloader, limits: MaterialExportLimits,
         beforeInstall: (@Sendable (RelativePath) throws -> Void)?,
         mark: @escaping @Sendable (URL) throws -> Void = { try DownloadOriginMark.apply(to: $0) }) {
        self.folder = folder
        self.downloader = downloader
        self.limits = limits
        self.beforeInstall = beforeInstall
        self.mark = mark
    }

    /// Throws only when nothing was attempted; after that, each file has its own result, including
    /// `cancelled` when the calling task is cancelled midway. `dryRun` creates and writes nothing.
    public func export(_ files: [MaterialExportFile], syncRoots: [URL], token: String,
                       access: NetworkAccess = .unrestricted, dryRun: Bool = false) async throws -> MaterialExportReport {
        if !dryRun {
            guard !isRunning else { throw MaterialExportError.busy }
            isRunning = true
        }
        defer { if !dryRun { isRunning = false } }

        var target = try Self.validate(folder, syncRoots: syncRoots)
        var seen: Set<String> = []
        let files = files.filter { seen.insert($0.identity).inserted }
        var exceeded: MaterialExportLimit?
        if files.count > limits.maximumFiles {
            exceeded = .files(requested: files.count, maximum: limits.maximumFiles)
            if !dryRun { throw MaterialExportError.limitExceeded(exceeded!) }
        }

        var manifest = ExportManifest.load(from: target)
        var store: FileStore?
        if FileManager.default.fileExists(atPath: target.path) { store = try Self.openStore(target) }
        var results = [MaterialExportResult?](repeating: nil, count: files.count)
        var pending: [(index: Int, path: RelativePath)] = []
        var reserved: Set<String> = []
        var bytes: Int64 = 0
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            func settle(_ status: MaterialExportStatus, _ path: String?) {
                results[index] = MaterialExportResult(identity: file.identity, status: status, path: path, size: file.size)
            }
            if let store, let entry = manifest.entry(for: file.identity), entry.revision == file.revision,
               try await Self.isUnchanged(entry, in: store) {
                settle(.alreadyPresent, entry.path)
                continue
            }
            guard file.size >= 0 else { settle(.failed(.invalidSize), nil); continue }
            guard file.downloadURL != nil else { settle(.failed(.missingURL), nil); continue }
            guard file.size <= downloader.maximumSize else { settle(.failed(.tooLarge), nil); continue }
            guard let preferred = Self.destination(for: file.pathComponents) else {
                settle(.failed(.invalidName), nil)
                continue
            }
            let (sum, overflow) = bytes.addingReportingOverflow(file.size)
            bytes = overflow ? .max : sum
            if dryRun {
                let path = await Self.expectedPath(preferred, in: store, reserved: &reserved)
                settle(.planned, path.value)
            } else {
                pending.append((index, preferred))
            }
        }
        if exceeded == nil, bytes > limits.maximumBytes {
            exceeded = .bytes(requested: bytes, maximum: limits.maximumBytes)
            if !dryRun { throw MaterialExportError.limitExceeded(exceeded!) }
        }

        var manifestSaved = true
        var transferred: Int64 = 0
        if !dryRun, !pending.isEmpty {
            do { try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true) }
            catch { throw MaterialExportError.folderUnavailable }
            // Again now that every folder exists: a link may have appeared while creating them.
            target = try Self.validate(target, syncRoots: syncRoots)
            let opened = try Self.openStore(target)
            store = opened
            // Stages and manifest temporaries a crashed run left behind.
            try? await opened.sweepUnreferencedStages(referencedPaths: [])
            ExportManifest.sweepTemporaries(in: target)

            manifestSaved = await Self.run(
                pending, of: files, into: opened, at: target, with: downloader, token: token, access: access,
                width: max(limits.concurrentDownloads, 1), beforeInstall: beforeInstall, mark: mark,
                manifest: &manifest, results: &results, transferred: &transferred)
        }

        // Only cancellation leaves a file without a result: it was never started.
        let settled = files.indices.map {
            results[$0] ?? MaterialExportResult(identity: files[$0].identity, status: .cancelled, path: nil, size: files[$0].size)
        }
        return MaterialExportReport(folder: target, results: settled, bytesToDownload: bytes, transferredBytes: transferred,
                                    exceededLimit: exceeded, manifestSaved: manifestSaved)
    }

    /// Downloads `pending` with at most `width` transfers at once, and installs them one at a time
    /// as they complete. Answers whether the manifest is saved.
    private static func run(
        _ pending: [(index: Int, path: RelativePath)], of files: [MaterialExportFile], into store: FileStore,
        at folder: URL, with downloader: RemoteDownloader, token: String, access: NetworkAccess, width: Int,
        beforeInstall: (@Sendable (RelativePath) throws -> Void)?, mark: @Sendable (URL) throws -> Void,
        manifest: inout ExportManifest, results: inout [MaterialExportResult?], transferred: inout Int64
    ) async -> Bool {
        var manifestSaved = true
        // One per export, as one per sync run: after a throttle no file is asked for any more (#866, #942).
        let refusal = ServerRefusal()
        await withTaskGroup(of: (Int, Result<StagedArtifact, any Error>, Int64).self) { group in
            var next = 0
            func startNext() {
                guard next < pending.count, !Task.isCancelled, refusal.error == nil else { return }
                let position = next
                let file = files[pending[position].index]
                group.addTask {
                    let received = ReceivedBytes()
                    do {
                        let artifact = try await downloader.download(
                            Self.candidate(file), token: token, access: access, into: store,
                            refusal: refusal, onBytes: { received.add($0) })
                        return (position, .success(artifact), received.count)
                    } catch {
                        return (position, .failure(error), received.count)
                    }
                }
                next += 1
            }
            for _ in 0..<width { startNext() }
            while let (position, outcome, received) = await group.next() {
                let (index, preferred) = pending[position]
                let file = files[index]
                transferred += received
                if case .success(let artifact) = outcome, !Task.isCancelled {
                    // On the stage, so the file never exists under its name without the mark.
                    try? mark(folder.appendingPathComponent(artifact.stagePath.value))
                }
                let (status, path) = await place(outcome, at: preferred, in: store, beforeInstall: beforeInstall)
                if let path, case .success(let artifact) = outcome {
                    manifest.record(.init(identity: file.identity, revision: file.revision,
                                          path: path.value, sha256: artifact.sha256))
                    manifestSaved = manifest.save(to: folder)
                }
                results[index] = MaterialExportResult(identity: file.identity, status: status, path: path?.value, size: file.size)
                startNext()
            }
        }
        // Those never asked for failed for the server's reason: left without a result they would read as
        // cancelled by the user.
        if !Task.isCancelled, case .throttled(let throttle) = refusal.error {
            for (index, _) in pending where results[index] == nil {
                results[index] = MaterialExportResult(identity: files[index].identity, status: .failed(.server(throttle.status)), path: nil, size: files[index].size)
            }
        }
        return manifestSaved
    }

    /// Installs one finished download, or discards its stage.
    private static func place(
        _ outcome: Result<StagedArtifact, any Error>, at preferred: RelativePath, in store: FileStore,
        beforeInstall: (@Sendable (RelativePath) throws -> Void)?
    ) async -> (MaterialExportStatus, RelativePath?) {
        switch outcome {
        case .failure(let error):
            return (Task.isCancelled ? .cancelled : status(for: error), nil)
        case .success(let artifact):
            do {
                try Task.checkCancellation()
                try beforeInstall?(preferred)
                if let installed = try await install(artifact, preferring: preferred, in: store) {
                    return (.downloaded, installed)
                }
                try? await store.discard(artifact)
                return (.failed(.noFreeName), nil)
            } catch {
                try? await store.discard(artifact)
                return (status(for: error), nil)
            }
        }
    }

    private static func validate(_ folder: URL, syncRoots: [URL]) throws -> URL {
        do { return try ExportDestinationPolicy.validate(folder, syncRoots: syncRoots) }
        catch let error as ExportDestinationError { throw MaterialExportError.destination(error) }
    }

    private static func openStore(_ folder: URL) throws -> FileStore {
        do { return try FileStore(root: folder) }
        catch { throw MaterialExportError.folderUnavailable }
    }

    private static func isUnchanged(_ entry: ExportManifest.Entry, in store: FileStore) async throws -> Bool {
        // The manifest is a file anyone can edit: a path that is not a plain relative one is ignored.
        guard let path = try? RelativePath(entry.path) else { return false }
        do { return try await store.inspect(path) == .present(sha256: entry.sha256) }
        catch is CancellationError { throw CancellationError() }
        catch { return false }
    }

    private static let highestSuffix = 999

    /// Moves the stage to `preferred`, or to its first free numbered variant. `install` expecting a
    /// missing file is an exclusive rename, so whatever holds a name keeps it.
    private static func install(_ artifact: StagedArtifact, preferring preferred: RelativePath,
                                in store: FileStore) async throws -> RelativePath? {
        var candidate = preferred
        for suffix in 1...(highestSuffix + 1) {
            if try await store.install(artifact, at: candidate, expectedLocal: .missing) == .installedNew {
                return candidate
            }
            guard suffix <= highestSuffix else { break }
            candidate = try LocalPathPolicy.destinationByAddingSuffix(suffix, to: preferred)
        }
        return nil
    }

    /// The name a dry run announces: an estimate, since only the install itself claims a name.
    private static func expectedPath(_ preferred: RelativePath, in store: FileStore?,
                                     reserved: inout Set<String>) async -> RelativePath {
        var candidate = preferred
        for suffix in 1...highestSuffix {
            var occupied = reserved.contains(candidate.comparisonKey)
            if !occupied, let store { occupied = (try? await store.destinationIsOccupied(candidate)) ?? false }
            if !occupied { break }
            guard let next = try? LocalPathPolicy.destinationByAddingSuffix(suffix, to: preferred) else { break }
            candidate = next
        }
        reserved.insert(candidate.comparisonKey)
        return candidate
    }

    private static let maximumDepth = 16

    /// `nil` when the components cannot make a path: none, too many, or refused by the platform.
    static func destination(for components: [String]) -> RelativePath? {
        guard !components.isEmpty, components.count <= maximumDepth else { return nil }
        var safe = components.dropLast().map(sanitized)
        safe.append(sanitizedFilename(components[components.count - 1]))
        return try? RelativePath(safe.joined(separator: "/"))
    }

    private static func sanitized(_ name: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in name.unicodeScalars {
            switch scalar.value {
            // Direction overrides can make `fdp.exe` read as `exe.pdf`.
            case 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069, 0x2F, 0x5C: scalars.append("_")
            default: scalars.append(scalar)
            }
        }
        var safe = LocalPathPolicy.component(String(scalars))
        // No hidden files, and nothing that can name the manifest or the staging folder.
        if safe.hasPrefix(".") { safe = "_" + safe.dropFirst() }
        return safe
    }

    /// Like `sanitized`, keeping the extension when a long name has to be shortened.
    private static func sanitizedFilename(_ name: String) -> String {
        let ext = (name as NSString).pathExtension
        guard name.utf8.count > 100, !ext.isEmpty, ext.utf8.count <= 16 else { return sanitized(name) }
        return sanitized((name as NSString).deletingPathExtension) + "." + sanitized(ext)
    }

    private static func candidate(_ file: MaterialExportFile) -> RemoteFileCandidate {
        RemoteFileCandidate(
            id: file.identity, courseID: 0, sectionID: 0, moduleID: 0, sectionName: "", moduleName: "",
            filename: file.pathComponents.last ?? "", remoteFilePath: "/", canonicalPluginPath: "",
            downloadURL: file.downloadURL, size: file.size, modifiedAt: nil,
            observedRevision: file.revision, isSupported: true)
    }

    private static func status(for error: any Error) -> MaterialExportStatus {
        if error is CancellationError { return .cancelled }
        // The export's refusal, stopping a request that was about to start.
        if case .throttled(let throttle) = error as? WeBeepAPIError { return .failed(.server(throttle.status)) }
        guard let error = error as? RemoteDownloadError else { return .failed(.disk) }
        switch error {
        case .missingURL: return .failed(.missingURL)
        case .invalidSize: return .failed(.invalidSize)
        case .unsafeURL: return .failed(.unsafeURL)
        case .unexpectedRedirect: return .failed(.unexpectedRedirect)
        case .transport(let code): return .failed(.server(code))
        case .throttled(let throttle): return .failed(.server(throttle.status))
        case .network(let failure): return .failed(.network(failure))
        case .invalidResponse, .unsupportedFile: return .failed(.invalidResponse)
        case .tooLarge: return .failed(.tooLarge)
        }
    }
}

/// Bytes one transfer delivered; the transport reports them from its own queue.
private final class ReceivedBytes: @unchecked Sendable {
    private let lock = NSLock()
    private var total: Int64 = 0
    var count: Int64 { lock.withLock { total } }
    func add(_ bytes: Int64) { lock.withLock { total += bytes } }
}

/// What earlier runs downloaded, kept in the export folder. It only ever saves downloads: a
/// missing, corrupt or unreadable manifest reads as empty, and files are then numbered.
struct ExportManifest: Codable, Equatable {
    struct Entry: Codable, Equatable {
        let identity: String
        let revision: String
        let path: String
        let sha256: String
    }

    static let filename = ".beepbar-export.json"
    private static let temporaryPrefix = ".beepbar-export-"
    private static let maximumBytes = 8 * 1_048_576
    static let maximumEntries = 5_000

    private var version = 1
    private var entries: [Entry] = []
    /// Position of each identity in `entries`; rebuilt on load, never stored.
    private var positions: [String: Int] = [:]

    private enum CodingKeys: String, CodingKey { case version, entries }

    init() {}

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        entries = try container.decode([Entry].self, forKey: .entries)
        reindex()
    }

    func entry(for identity: String) -> Entry? {
        positions[identity].map { entries[$0] }
    }

    mutating func record(_ entry: Entry) {
        if let position = positions[entry.identity] {
            entries[position] = entry
        } else {
            positions[entry.identity] = entries.count
            entries.append(entry)
            if entries.count > Self.maximumEntries {
                entries.removeFirst(entries.count - Self.maximumEntries)
                reindex()
            }
        }
    }

    private mutating func reindex() {
        positions = Dictionary(entries.enumerated().map { ($1.identity, $0) }, uniquingKeysWith: { $1 })
    }

    static func load(from folder: URL) -> ExportManifest {
        let url = folder.appendingPathComponent(filename)
        // The type is read without following links, so a link to a device is never opened.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.size] as? NSNumber)?.intValue ?? .max <= maximumBytes,
              let data = try? Data(contentsOf: url),
              let manifest = try? JSONDecoder().decode(ExportManifest.self, from: data),
              manifest.version == 1 else { return ExportManifest() }
        return manifest
    }

    /// Private and atomic. `false` if it could not be written.
    func save(to folder: URL) -> Bool {
        do {
            try PrivateFile.replace(folder.appendingPathComponent(Self.filename), with: JSONEncoder().encode(self),
                                    temporaryName: "\(Self.temporaryPrefix)\(UUID().uuidString).tmp")
            return true
        } catch {
            return false
        }
    }

    static func sweepTemporaries(in folder: URL) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasPrefix(temporaryPrefix) && name.hasSuffix(".tmp") {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}
