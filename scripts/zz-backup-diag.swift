import Foundation

let attribute = "com.apple.metadata:com_apple_backup_excludeItem"
func onDisk(_ url: URL) -> Bool { getxattr(url.path, attribute, nil, 0, 0, 0) >= 0 }
func resource(_ path: URL) -> Bool? {
    let fresh = URL(fileURLWithPath: path.path)
    return (try? fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup ?? nil
}
func set(_ path: URL, _ value: Bool) throws {
    var url = URL(fileURLWithPath: path.path)
    var values = URLResourceValues()
    values.isExcludedFromBackup = value
    try url.setResourceValues(values)
}
final class Tally: @unchecked Sendable {
    let lock = NSLock()
    var counts: [String: Int] = [:]
    func add(_ key: String) { lock.lock(); counts[key, default: 0] += 1; lock.unlock() }
}
let tally = Tally()
let folder = FileManager.default.temporaryDirectory.appendingPathComponent("diag-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
DispatchQueue.concurrentPerform(iterations: 16) { worker in
    for round in 0..<600 {
        let file = folder.appendingPathComponent("\(worker)-\(round)")
        let temporary = folder.appendingPathComponent("\(worker)-\(round).tmp")
        do {
            // The product's save: excluded while empty, written, renamed into place.
            FileManager.default.createFile(atPath: temporary.path, contents: nil)
            try set(temporary, true)
            try Data("x".utf8).write(to: temporary)
            _ = rename(temporary.path, file.path)
            if !onDisk(file) { tally.add("product save: not on disk") }
            // As the old test: cleared through the URL API and set again at once.
            try set(file, false)
            try set(file, true)
            if !onDisk(file) { tally.add("api clear, set: not on disk at once") }
            usleep(100_000)
            if !onDisk(file) { tally.add("api clear, set: not on disk 100 ms later") }
            // As the new test: cleared with the system call.
            removexattr(file.path, attribute, 0)
            try set(file, true)
            if !onDisk(file) { tally.add("removexattr, set: not on disk at once") }
            usleep(100_000)
            if !onDisk(file) { tally.add("removexattr, set: not on disk 100 ms later") }
        } catch { tally.add("error \(error)") }
        try? FileManager.default.removeItem(at: file)
    }
}
print("rounds=9600 mismatches=\(tally.counts)")
try? FileManager.default.removeItem(at: folder)
