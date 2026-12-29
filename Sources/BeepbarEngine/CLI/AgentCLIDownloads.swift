import BeepbarCore
import Foundation

// `download` and the download side of `operations`: files copied outside the sync (#599's exporter), one operation at a
// time. Nothing here writes to the sync database or to the sync folder.

extension AgentCLI {
    /// Settings key of the download folder, chosen in the app only: no command argument names it.
    public static let exportFolderSettingsKey = EngineSettings.Key.agentDownloadsDir
    static let usageSettingsKey = EngineSettings.Key.prefix + "agent-downloads.v1"
    static let maximumBytesPerDay: Int64 = 5 * 1_073_741_824
    static let keptOperations = 32

    struct Item: Sendable {
        let id: String
        var status: String
        var path: String?
        var size: Int64
        var error: String?
    }

    struct DownloadOperation {
        let id: UUID
        var items: [Item]
        /// Bytes set out to be downloaded.
        let bytes: Int64
        /// `running`, `done`, `partial` (some files failed), `failed` (the export could not go on) or `cancelled`.
        var state: String
        var task: Task<Void, Never>?

        var exitCode: Int32 {
            switch state {
            case "cancelled": 4
            case "failed": 1
            case "partial": 3
            default: 0
            }
        }

        var summary: [String: Any] {
            ["operationId": id.uuidString, "kind": "download", "state": state, "bytes": bytes, "files": items.count]
        }

        var fields: [String: Any] {
            ["operationId": id.uuidString, "kind": "download", "state": state, "bytes": bytes, "items": items.map { AgentCLI.fields($0) }]
        }
    }

    private struct DayUsage: Codable {
        /// The operation the bytes belong to.
        var id: UUID?
        let at: Date
        var bytes: Int64
    }

    /// What one request asks for, worked out before anything is written.
    private struct Plan {
        /// Settled without a download, or waiting for one.
        var items: [Item] = []
        var files: [MaterialExportFile] = []
        /// Index in `items` of each file's identity.
        var indices: [String: Int] = [:]
    }

    // MARK: Commands

    func download(_ request: AgentCLIDownloadRequest, in session: Session) async throws -> AgentCLIResponse {
        var plan = try await makePlan(request.ids, in: session)
        let folder = dependencies.exportFolder()
        let roots = try await syncRoots(session.context)
        let exporter = makeExporter(folder, in: session)
        // Also with nothing to download: a refused folder is said before anything else.
        let preview = try await exporter.export(plan.files, syncRoots: roots, token: session.token, dryRun: true)
        if preview.exceededLimit != nil || usedToday() + preview.bytesToDownload > Self.maximumBytesPerDay {
            throw AgentCLIError.limitExceeded
        }
        apply(preview, to: &plan)
        try requireCurrent(session)
        if request.dryRun {
            return .success([
                "dryRun": true, "bytes": preview.bytesToDownload, "confirmationRequired": false,
                "items": plan.items.map { Self.fields($0) },
            ])
        }
        // No suspension from here to the start of the task, so two commands cannot both pass.
        guard !isShutDown else { throw AgentCLIError.cancelled }
        guard !operations.contains(where: { $0.state == "running" }) else { throw AgentCLIError.busy }
        guard usedToday() + preview.bytesToDownload <= Self.maximumBytesPerDay else { throw AgentCLIError.limitExceeded }
        let needed = preview.results.contains { $0.status == .planned }
        var operation = DownloadOperation(id: UUID(), items: plan.items, bytes: preview.bytesToDownload, state: needed ? "running" : "done")
        if !needed {
            if operation.items.contains(where: { $0.status == "failed" }) { operation.state = "partial" }
        } else {
            for index in operation.items.indices where operation.items[index].status == "planned" {
                operation.items[index].status = "pending"
            }
            let pending = plan
            let id = operation.id
            // Charged before the first byte, so that quitting midway cannot lift the day's limit.
            reserve(preview.bytesToDownload, for: id)
            operation.task = Task { await self.run(id, plan: pending, with: exporter, syncRoots: roots, session: session) }
        }
        operations.append(operation)
        while operations.count > Self.keptOperations, let index = operations.firstIndex(where: { $0.state != "running" }) {
            operations.remove(at: index)
        }
        return try await operationReport(id: operation.id, wait: request.wait, in: session)
    }

    /// The account or site changed: its downloads stop and are not shown to the next one.
    func dropOperations() {
        for operation in operations { operation.task?.cancel() }
        operations = []
    }

    // MARK: Planning

    private func makePlan(_ ids: [String], in session: Session) async throws -> Plan {
        let enrolled = try await enrolledCourses(in: session).value
        let names = Dictionary(enrolled.map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first })
        var listings: [Int64: Listing] = [:]
        var rows: [String: MaterialRow] = [:]
        for course in Set(ids.compactMap(AgentCLICommand.courseID(ofMaterial:))).sorted() {
            guard names[course] != nil else { throw AgentCLIError.notEnrolled }
            let found = try await listing(course, in: session).value
            listings[course] = found
            for row in found.rows { rows[row.id] = row }
        }
        let synced: [String: Baseline]
        var store: FileStore?
        if let root = session.context.readableRoot, let records = try? await dependencies.syncedFiles(root) {
            synced = records
            store = try? FileStore(root: URL(fileURLWithPath: root.path, isDirectory: true))
        } else {
            synced = [:]
        }

        var plan = Plan()
        for id in ids {
            // An unknown id stops the whole request: the agent's list is out of date.
            guard let row = rows[id] else { throw AgentCLIError.notFound }
            var item = Item(id: id, status: "failed", path: nil, size: row.size ?? 0, error: "not_downloadable")
            if row.downloadable, let remoteID = row.remoteID, let file = listings[row.courseID]?.files[remoteID] {
                if let store, let root = session.context.readableRoot, let baseline = synced[remoteID],
                   baseline.remoteRevision == file.observedRevision,
                   (try? await store.inspect(baseline.relativePath)) == .present(sha256: baseline.sha256) {
                    item.status = "already_present"
                    item.path = URL(fileURLWithPath: root.path, isDirectory: true)
                        .appendingPathComponent(baseline.relativePath.value).path
                } else {
                    item.status = "planned"
                    let identity = "\(session.scope.siteID):\(remoteID)"
                    let folders = [session.scope.siteID, names[row.courseID] ?? "", row.sectionName]
                        + row.folderPath.split(separator: "/").map(String.init)
                    plan.files.append(MaterialExportFile(
                        identity: identity, revision: file.observedRevision, downloadURL: file.downloadURL, size: file.size,
                        pathComponents: folders.filter { !$0.isEmpty } + [file.filename]))
                    plan.indices[identity] = plan.items.count
                }
                item.error = nil
            }
            plan.items.append(item)
        }
        return plan
    }

    /// Folders downloads must stay out of: the configured one, which has to be there to be checked,
    /// and every other one the database knows that still exists.
    private func syncRoots(_ context: AgentCLIContext) async throws -> [URL] {
        let registered: [String]
        do { registered = try await dependencies.registeredRoots() } catch { throw AgentCLIError.folderUnavailable }
        var paths = registered.filter { $0 != context.configuredRootPath && FileManager.default.fileExists(atPath: $0) }
        if let configured = context.configuredRootPath { paths.append(configured) }
        return paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// One download at a time, and the account, folder and switch are checked again before each file
    /// gets its name: a sign-out stops a long export.
    private func makeExporter(_ folder: URL, in session: Session) -> MaterialExporter {
        let current = dependencies.context
        let started = session.context
        return MaterialExporter(
            folder: folder, downloader: dependencies.downloader(MoodleSite.site(id: session.scope.siteID)),
            limits: MaterialExportLimits(concurrentDownloads: 1),
            mayInstall: {
                let now = current()
                guard now.isAllowed, now.account == .connected, now.siteID == started.siteID,
                      now.accountEpoch == started.accountEpoch,
                      // From none to the configured folder is its check ending (#852); another folder changes the path below.
                      started.readableRoot == nil || now.readableRoot == started.readableRoot,
                      now.configuredRootPath == started.configuredRootPath else {
                    // Ends the whole operation, not only this file.
                    withUnsafeCurrentTask { $0?.cancel() }
                    throw CancellationError()
                }
            })
    }

    // MARK: Running

    private func run(_ id: UUID, plan: Plan, with exporter: MaterialExporter, syncRoots: [URL], session: Session) async {
        var plan = plan
        var state = "done"
        // An export that throws attempted nothing.
        var transferred: Int64 = 0
        do {
            let report = try await exporter.export(plan.files, syncRoots: syncRoots, token: session.token)
            apply(report, to: &plan)
            transferred = report.transferredBytes
            if report.results.contains(where: { $0.status == .cancelled }) { state = "cancelled" }
        } catch {
            state = error is CancellationError ? "cancelled" : "failed"
            for index in plan.items.indices where plan.items[index].status == "planned" {
                plan.items[index].status = state
                if state == "failed" { plan.items[index].error = AgentCLIError(error).code }
            }
        }
        if state == "done", plan.items.contains(where: { $0.status == "failed" }) { state = "partial" }
        settleUsage(of: id, transferred: transferred)
        log("download_finished", ids: plan.items.map(\.id), outcome: state)
        guard let index = operations.firstIndex(where: { $0.id == id }) else { return }
        operations[index].items = plan.items
        operations[index].state = state
        operations[index].task = nil
    }

    private func apply(_ report: MaterialExportReport, to plan: inout Plan) {
        for result in report.results {
            guard let index = plan.indices[result.identity] else { continue }
            plan.items[index].path = result.path.map { report.folder.appendingPathComponent($0).path }
            plan.items[index].error = nil
            switch result.status {
            case .downloaded: plan.items[index].status = "downloaded"
            case .alreadyPresent: plan.items[index].status = "already_present"
            case .planned: plan.items[index].status = "planned"
            case .cancelled: plan.items[index].status = "cancelled"
            case .failed(let failure):
                plan.items[index].status = "failed"
                plan.items[index].error = Self.code(failure)
            }
        }
    }

    // MARK: Daily limit

    private func recentUsage() -> [DayUsage] {
        let now = dependencies.now()
        let usage = dependencies.loadUsage().flatMap { try? JSONDecoder().decode([DayUsage].self, from: $0) } ?? []
        return usage.filter { $0.at > now.addingTimeInterval(-86_400) }
    }

    private func usedToday() -> Int64 { recentUsage().reduce(0) { $0 + max(0, $1.bytes) } }

    private func reserve(_ bytes: Int64, for id: UUID) {
        guard bytes > 0 else { return }
        save(recentUsage() + [DayUsage(id: id, at: dependencies.now(), bytes: bytes)])
    }

    /// Gives back the part of a reservation that was never transferred.
    private func settleUsage(of id: UUID, transferred: Int64) {
        var usage = recentUsage()
        guard let index = usage.firstIndex(where: { $0.id == id }) else { return }
        usage[index].bytes = min(usage[index].bytes, max(transferred, 0))
        if usage[index].bytes == 0 { usage.remove(at: index) }
        save(usage)
    }

    private func save(_ usage: [DayUsage]) {
        if let data = try? JSONEncoder().encode(usage) { dependencies.saveUsage(data) }
    }

    // MARK: Output

    static func fields(_ item: Item) -> [String: Any] {
        var fields: [String: Any] = [
            "id": item.id, "status": item.status, "size": item.size, "path": item.path.map { $0 as Any } ?? NSNull(),
        ]
        fields["error"] = item.error
        return fields
    }

    static func code(_ failure: MaterialExportFailure) -> String {
        switch failure {
        case .invalidName: "invalid_name"
        case .missingURL: "missing_url"
        case .invalidSize: "invalid_size"
        case .unsafeURL: "unsafe_url"
        case .unexpectedRedirect: "unexpected_redirect"
        case .server: "service_unavailable"
        case .network: "offline"
        case .invalidResponse: "incompatible_response"
        case .tooLarge: "too_large"
        case .disk: "disk"
        case .noFreeName: "no_free_name"
        }
    }
}
