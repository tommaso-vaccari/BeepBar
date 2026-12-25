// Temporary CI probe for #793: the real ExceptionLog.swift in a SwiftUI app. Not for merge.
import AppKit
import SwiftUI

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let scenario = CommandLine.arguments[1]
        print("application class: \(type(of: NSApplication.shared))"); fflush(nil)
        Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { _ in
            let raise = { NSException(name: .genericException, reason: "from \(scenario) /Users/x/file", userInfo: nil).raise() }
            if scenario == "job" { Task { @MainActor in NSException(name: .genericException, reason: "from job /Users/x/file", userInfo: nil).raise() } }
            else { raise() }
        }
        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { _ in print("alive"); fflush(nil); exit(0) }
    }
}
struct ProbeApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    var body: some Scene { Settings { EmptyView() } }
}
@main struct Entry {
    @MainActor static func main() {
        ExceptionLog.install()
        ProbeApp.main()
    }
}
