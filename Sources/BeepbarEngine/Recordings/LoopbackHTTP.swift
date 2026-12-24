import Foundation

/// The little HTTP that a media player needs from a server on the same machine: GET and HEAD, one range, one answer per
/// connection. No sockets here.
public enum LoopbackHTTP {
    public typealias Handler = @Sendable (_ path: String) async -> Response

    public struct Response: Sendable, Equatable {
        public var status: Int, contentType: String, body: Data
        public init(status: Int, contentType: String = "text/plain", body: Data = Data()) {
            (self.status, self.contentType, self.body) = (status, contentType, body)
        }
        public static let notFound = Response(status: 404)
    }

    struct Request: Equatable {
        var method: String, path: String, range: String?
    }

    /// Everything a request may take. A player's is a few hundred bytes.
    static let maximumRequestBytes = 16 * 1024
    static let headEnd = Data("\r\n\r\n".utf8)

    /// `head`: up to and with the empty line.
    static func request(_ head: Data) -> Request? {
        guard let text = String(data: head, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ")
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else { return nil }
        let range = lines.dropFirst().first { $0.lowercased().hasPrefix("range:") }.map { $0.dropFirst(6).trimmingCharacters(in: .whitespaces) }
        return Request(method: String(parts[0]), path: String(parts[1].split(separator: "?", maxSplits: 1).first ?? ""), range: range)
    }

    static func answer(_ response: Response, to request: Request) -> Data {
        var (status, body, extra) = (response.status, response.body, "")
        if status == 200, let range = request.range, let slice = byteRange(range, length: body.count) {
            extra = "Content-Range: bytes \(slice.lowerBound)-\(slice.upperBound)/\(body.count)\r\n"
            status = 206
            body = body.subdata(in: slice.lowerBound..<(slice.upperBound + 1))
        }
        let reason = [200: "OK", 206: "Partial Content", 404: "Not Found", 405: "Method Not Allowed"][status] ?? "Error"
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(response.contentType)\r\nContent-Length: \(body.count)\r\n\(extra)Accept-Ranges: bytes\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        return request.method == "HEAD" ? Data(head.utf8) : Data(head.utf8) + body
    }

    /// One range; anything else gets the whole.
    static func byteRange(_ header: String, length: Int) -> ClosedRange<Int>? {
        guard length > 0, header.hasPrefix("bytes="), !header.contains(",") else { return nil }
        let ends = header.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard ends.count == 2 else { return nil }
        if ends[0].isEmpty {
            guard let suffix = Int(ends[1]), suffix > 0 else { return nil }
            return max(0, length - suffix)...(length - 1)
        }
        guard let start = Int(ends[0]), start >= 0, start < length,
              let end = ends[1].isEmpty ? length - 1 : Int(ends[1]).map({ min($0, length - 1) }), end >= start else { return nil }
        return start...end
    }
}
