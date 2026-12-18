import Foundation

/// What the engine asks the host to show. The decision (whether, when, deduplication) stays in the
/// engine; the host only delivers it.
public struct EngineNotification: Sendable, Equatable {
    public var id: String
    public var title: String
    public var body: String

    public init(id: String, title: String, body: String) {
        self.id = id
        self.title = title
        self.body = body
    }
}

public protocol NotificationSink: Sendable {
    func deliver(_ n: EngineNotification)
}
