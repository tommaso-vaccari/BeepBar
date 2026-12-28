#if os(Windows)
@testable import BeepbarCore
import Foundation
import FoundationNetworking
import Testing
import WinSDK

/// The headers WinHTTP hands over one by one: a fake transport would have them all, whatever the real one drops (#866).
@Suite struct WindowsHTTPHeadersTests {
    @Test func aThrottleKeepsItsRetryAfterAndTheServersDate() async throws {
        let answer = "HTTP/1.1 503 Busy\r\nDate: Sun, 06 Nov 1994 08:49:37 GMT\r\nRetry-After: Sun, 06 Nov 1994 08:54:37 GMT\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        var startup = WSADATA()
        try #require(WSAStartup(0x0202, &startup) == 0)
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        try #require(listener != INVALID_SOCKET)
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        var size = Int32(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, size) == 0 && listen(listener, 1) == 0 && getsockname(listener, $0, &size) == 0 }
        }
        try #require(bound)
        let request = URLRequest(url: URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/")!)
        // A thread of its own: `accept` blocks, and on the shared ones it can wait minutes for its turn next to the other suites.
        Thread.detachNewThread {
            let client = accept(listener, nil, nil)
            guard client != INVALID_SOCKET else { return }
            defer { closesocket(client) }
            var buffer = [CChar](repeating: 0, count: 4_096)
            _ = recv(client, &buffer, Int32(buffer.count), 0)
            _ = answer.withCString { send(client, $0, Int32(answer.utf8.count), 0) }
        }
        let expected = WeBeepAPIError.throttled(ServerThrottle(status: 503, retryAfter: 300))
        await #expect(throws: expected) {
            try await BoundedMetadataResponse(limit: 16).run(request, using: WindowsHTTPTransport(defaultTimeout: 30))
        }
        closesocket(listener) // ends an accept that no request ever reached
    }
}
#endif
