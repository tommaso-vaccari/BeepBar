import Foundation

// The local action log (#600): time, command, ids and outcome. Never a token, a key, an address,
// a name from the site or the text an agent searched for.

extension AgentCLI {
    /// The log and one older copy of it are kept, each about this size.
    static let maximumLogBytes = 262_144

    func log(_ command: AgentCLICommand, outcome: String, context: AgentCLIContext) {
        // Switched off, the agent interface leaves no trace of its own.
        guard context.isAllowed else { return }
        switch command {
        case .searchCourses: log("courses search", ids: [], outcome: outcome)
        case .courseInfo(let id): log("courses info", ids: [String(id)], outcome: outcome)
        case .enrol(let id, let dryRun): log(dryRun ? "courses enrol dry-run" : "courses enrol", ids: [String(id)], outcome: outcome)
        case .leaveCourse(let id, let dryRun): log(dryRun ? "courses leave dry-run" : "courses leave", ids: [String(id)], outcome: outcome)
        case .joinedCourses: log("courses joined", ids: [], outcome: outcome)
        case .selectCourse(let id, let enabled, let dryRun):
            log("courses \(enabled ? "enable" : "disable")\(dryRun ? " dry-run" : "")", ids: [String(id)], outcome: outcome)
        case .materials(let request): log("materials", ids: request.courseIDs.map { String($0) }, outcome: outcome)
        case .download(let request): log(request.dryRun ? "download dry-run" : "download", ids: request.ids, outcome: outcome)
        case .operations(let id, _): log("operations", ids: id.map { [$0.uuidString] } ?? [], outcome: outcome)
        case .sync(let courseID, _): log("sync", ids: courseID.map { [String($0)] } ?? [], outcome: outcome)
        case .cancelSync(let id): log("sync cancel", ids: [id.uuidString], outcome: outcome)
        case .status: log("status", ids: [], outcome: outcome)
        case .runs(let id): log("runs", ids: id.map { [$0.uuidString] } ?? [], outcome: outcome)
        case .settings: log("settings", ids: [], outcome: outcome)
        case .setSetting(let setting, let value, let dryRun):
            log(dryRun ? "settings set dry-run" : "settings set", ids: [setting.rawValue, value], outcome: outcome)
        case .listRecordings(let courseID, _): log("recordings", ids: courseID.map { [String($0)] } ?? [], outcome: outcome)
        // A lesson added by its link has an id of its own, never the link.
        case .playRecording(let id, _): log("recordings play", ids: [id], outcome: outcome)
        case .listConflicts: log("conflicts list", ids: [], outcome: outcome)
        case .keepBoth(let id, let dryRun):
            log(dryRun ? "conflicts resolve dry-run" : "conflicts resolve", ids: [PendingChoice.conflictID(id)], outcome: outcome)
        }
    }

    /// One JSON line, in a file only the user can read. A log that cannot be written stops nothing.
    func log(_ command: String, ids: [String], outcome: String) {
        guard let file = dependencies.logFile else { return }
        let entry: [String: Any] = [
            "time": Self.text(dependencies.now()), "command": command, "ids": ids, "outcome": outcome,
        ]
        guard var line = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
        line.append(0x0A)
        CappedLog.append(line, to: file, limit: Self.maximumLogBytes)
    }
}

/// A log file and one older copy of it (`.1`), each about `limit` bytes.
public enum CappedLog {
    /// Adds `line` to a file only the user can read. What cannot be written is dropped. One caller at a time.
    public static func append(_ line: Data, to file: URL, limit: Int) {
        let manager = FileManager.default
        let size = (try? manager.attributesOfItem(atPath: file.path))?[.size] as? Int
        if let size, size + line.count > limit {
            let older = file.appendingPathExtension("1")
            try? manager.removeItem(at: older)
            try? manager.moveItem(at: file, to: older)
        }
        if !manager.fileExists(atPath: file.path) {
            try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }
}
