import Foundation

public protocol PowerStatus: Sendable {
    var isLowPower: Bool { get }
}
