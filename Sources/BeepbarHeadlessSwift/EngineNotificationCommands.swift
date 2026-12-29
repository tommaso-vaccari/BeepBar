// The notification command (#463, #462). The host reads NOTIFICATIONS (model 11), shows the items in order and
// acknowledges the last one the OS accepted. Same precedence as EngineCommands.swift.

import BeepbarEngine
import Foundation

/// The engine checks `upToID` against the last published snapshot: negative or above `lastId` is E_INVALID_ARGUMENT.
@_cdecl("beepbar_engine_notifications_ack")
public func beepbarEngineNotificationsAck(_ engine: UnsafeMutableRawPointer?, _ upToID: Int64) -> Int32 {
    submit(.acknowledgeNotifications(upToID: upToID), to: engine)
}
