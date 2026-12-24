import BeepbarCore
import BeepbarEngine
import Combine
import Foundation

/// The running sync's progress, apart from the controller so that only the views that show it redraw.
/// The engine throttles the updates.
@MainActor final class SyncProgressStore: ObservableObject {
    private static let empty = SyncProgress(completed: 0, total: 0, installed: 0, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0)
    @Published private(set) var progress = empty

    func clear() { progress = Self.empty }
    func show(_ value: SyncProgress) { progress = value }
}
