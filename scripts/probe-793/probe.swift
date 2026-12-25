// Temporary CI probe for #793: does an NSException unwinding through a main-actor job leave the
// runtime's executor record dangling, so that a later isolation check crashes? Not for merge.
import AppKit

@_silgen_name("swift_task_getCurrentExecutor") func currentExecutor() -> (UInt, UInt)

func say(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

/// The `@objc` thunk of an isolated method carries the compiler's executor check.
@MainActor final class Target: NSObject {
    @objc func ping() { say("  check ran and returned") }
}

/// Overwrites the stack below the caller, where the dead job's frame was.
@inline(never) func scribble(_ depth: Int) -> Int {
    withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 512) { buffer in
        buffer.initialize(repeating: 0x4141_4141_4141_4141)
        let rest = depth == 0 ? 0 : scribble(depth - 1)
        return rest + Int(buffer[depth % 512] & 1)
    }
}

@main struct Probe {
    static func main() {
        let scenario = CommandLine.arguments[1], check = CommandLine.arguments[2]
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let target = MainActor.assumeIsolated { Target() }
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: false) { _ in
            say("  before: executor \(currentExecutor())")
            Task { @MainActor in
                if scenario == "after-await" { await Task.yield() }
                if scenario != "control" {
                    say("  raising inside a main-actor job")
                    NSException(name: .genericException, reason: "probe", userInfo: nil).raise()
                }
            }
        }
        Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { _ in
            say("  survived; plain timer callback: executor \(currentExecutor())")
            say("  scribbled \(scribble(64))")
            switch check {
            case "thunk": _ = target.perform(#selector(Target.ping))
            case "assume": MainActor.assumeIsolated { say("  assumeIsolated passed") }
            default:
                DispatchQueue.main.async { say("  DispatchQueue.main.async block ran") }
                Task { @MainActor in
                    say("  later main-actor task started")
                    await Task.detached {}.value
                    say("  later main-actor task hopped away and back")
                }
            }
        }
        Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { _ in say("  end"); exit(0) }
        app.run()
    }
}
