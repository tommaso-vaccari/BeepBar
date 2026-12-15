// Prints "<windowID> <x> <y> <w> <h>" of the largest on-screen window owned by <pid> (points).
// Usage: winid <pid> [timeoutSeconds]   Exit 1 when none appears.
import CoreGraphics
import Foundation

let args = CommandLine.arguments
guard args.count >= 2, let pid = Int32(args[1]) else { fputs("usage: winid <pid> [timeout]\n", stderr); exit(2) }
let deadline = Date().addingTimeInterval(Double(args.count > 2 ? args[2] : "10") ?? 10)
repeat {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    var best: (Int, [String: Double], Double)?
    for info in list where (info[kCGWindowOwnerPID as String] as? Int32) == pid {
        guard let number = info[kCGWindowNumber as String] as? Int,
              let b = info[kCGWindowBounds as String] as? [String: Double],
              (info[kCGWindowLayer as String] as? Int ?? 0) == 0 else { continue }
        let area = (b["Width"] ?? 0) * (b["Height"] ?? 0)
        if area > (best?.2 ?? 0) { best = (number, b, area) }
    }
    if let best {
        print(best.0, Int(best.1["X"] ?? 0), Int(best.1["Y"] ?? 0), Int(best.1["Width"] ?? 0), Int(best.1["Height"] ?? 0))
        exit(0)
    }
    Thread.sleep(forTimeInterval: 0.2)
} while Date() < deadline
exit(1)
