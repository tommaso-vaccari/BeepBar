import BeepbarEngine
import Foundation

/// Low Power Mode as 4.0.x reads it (`AutomaticSyncEnvironment.system`): asked at each use, never watched.
struct MacPowerStatus: PowerStatus {
    private let lowPowerMode: @Sendable () -> Bool

    init(lowPowerMode: @escaping @Sendable () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }) {
        self.lowPowerMode = lowPowerMode
    }

    var isLowPower: Bool { lowPowerMode() }
}
