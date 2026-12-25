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
        FileManager.default.createFile(atPath: file.path, contents: Data("x".utf8))
        do {
            // The test's sequence: excluded, cleared, excluded again.
            for (step, value) in [("set", true), ("clear", false), ("again", true)] {
                try set(file, value)
                let disk = onDisk(file), read = resource(file)
                if disk != value { tally.add("\(step): disk=\(disk) expected=\(value)") }
                if read != value {
                    tally.add("\(step): resource=\(String(describing: read)) disk=\(disk) expected=\(value)")
                    Thread.sleep(forTimeInterval: 0.2)
                    tally.add("\(step):   200 ms later resource=\(String(describing: resource(file))) disk=\(onDisk(file))")
                }
            }
        } catch { tally.add("error \(error)") }
        try? FileManager.default.removeItem(at: file)
    }
}
print("rounds=9600 mismatches=\(tally.counts)")
try? FileManager.default.removeItem(at: folder)
