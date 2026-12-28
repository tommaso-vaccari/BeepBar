import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The server asked for fewer requests (#866): a 429, or a 503 that says when to come back. A bare 503 is not
/// one: it is often a single broken file, and must not stop the others.
public struct ServerThrottle: Sendable, Equatable {
    /// The longest `Retry-After` obeyed: a wrong header must not switch automatic sync off for weeks.
    public static let maximumDelay: TimeInterval = 86_400

    public let status: Int
    /// Seconds to wait, `0...maximumDelay`; nil when the server did not say, or said it unreadably.
    public let retryAfter: TimeInterval?

    public init(status: Int, retryAfter: TimeInterval?) {
        self.status = status
        self.retryAfter = retryAfter
    }

    init?(_ response: HTTPURLResponse) {
        let header = response.value(forHTTPHeaderField: "Retry-After")
        guard response.statusCode == 429 || (response.statusCode == 503 && header != nil) else { return nil }
        // Measured against the server's own clock when it sends one: this computer's may be wrong.
        let now = response.value(forHTTPHeaderField: "Date").flatMap(Self.date) ?? Date()
        self.init(status: response.statusCode, retryAfter: Self.delay(header, now: now))
    }

    /// `Retry-After` is a whole number of seconds or an HTTP date (RFC 9110 §10.2.3).
    static func delay(_ header: String?, now: Date) -> TimeInterval? {
        guard let text = header?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        // Digits only, so `Double` reads no sign, exponent or `nan`; any length of them is a number.
        let isNumber = text.utf8.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
        guard let seconds = isNumber ? Double(text) : date(text)?.timeIntervalSince(now) else { return nil }
        return min(max(seconds, 0), maximumDelay)
    }

    /// The three forms RFC 9110 §5.6.7 asks a recipient to read.
    private static func date(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        for format in ["EEE, dd MMM yyyy HH:mm:ss 'GMT'", "EEEE, dd-MMM-yy HH:mm:ss 'GMT'", "EEE MMM d HH:mm:ss yyyy"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }
}
