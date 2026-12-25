import Foundation
import Sparkle

@MainActor final class UpdaterController {
    static let shared = UpdaterController()

    static var startsAutomatically: Bool {
#if DEBUG
        false
#else
        true
#endif
    }

    let controller = SPUStandardUpdaterController(startingUpdater: startsAutomatically, updaterDelegate: nil, userDriverDelegate: nil)

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }

    /// Sparkle downloads and installs eligible updates automatically; scheduled checks must
    /// be enabled too, otherwise this switch would promise work that never runs.
    var automaticallyInstallsUpdates: Bool {
        get { controller.updater.automaticallyDownloadsUpdates }
        set {
            if newValue { controller.updater.automaticallyChecksForUpdates = true }
            controller.updater.automaticallyDownloadsUpdates = newValue
        }
    }

    var lastUpdateCheckDate: Date? { controller.updater.lastUpdateCheckDate }

    var automaticallyChecksForUpdates: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }
}
