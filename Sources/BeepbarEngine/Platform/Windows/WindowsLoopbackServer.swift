#if os(Windows)
import Foundation
import WinSDK

/// `LoopbackHTTP` on a socket of 127.0.0.1, at a port of its own. At rest it is one thread asleep in `accept`.
/// Every connection closes its own socket whatever happens to the server meanwhile (#414).
public final class WindowsLoopbackServer: LoopbackServing, @unchecked Sendable {
    static let maximumConnections = 8
    public let port: UInt16
    private let listener: SOCKET
    private let lock = NSLock()
    private var connections: Set<SOCKET> = []
    private var isStopped = false

    private static let winsock: Bool = {
        var data = WSADATA()
        return WSAStartup(0x0202, &data) == 0
    }()

    public init(_ handler: @escaping LoopbackHTTP.Handler) throws {
        guard Self.winsock else { throw LiveAudioFetchError.unexpected }
        let listener = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP.rawValue)
        guard listener != Self.none else { throw LiveAudioFetchError.unexpected }
        // No program BeepBar starts may keep it open.
        SetHandleInformation(HANDLE(bitPattern: UInt(listener)), DWORD(HANDLE_FLAG_INHERIT), 0)
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        var length = Int32(MemoryLayout<sockaddr_in>.size)
        let isBound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, length) == 0 && listen(listener, 16) == 0 && getsockname(listener, $0, &length) == 0 }
        }
        guard isBound else { closesocket(listener); throw LiveAudioFetchError.unexpected }
        self.listener = listener
        port = UInt16(bigEndian: address.sin_port)
        let thread = Thread { [weak self] in
            while true {
                let connection = accept(listener, nil, nil)
                // A player that gave up before its turn is no reason to leave the others without an answer.
                if connection == Self.none, WSAGetLastError() == WSAECONNRESET { continue }
                guard connection != Self.none else { return } // stopped
                guard let self else { closesocket(connection); return }
                self.serve(connection, handler)
            }
        }
        thread.stackSize = 256 * 1024
        thread.start()
    }

    deinit { stop() }

    private static let none = ~SOCKET(0)

    public func stop() {
        lock.withLock {
            guard !isStopped else { return }
            isStopped = true
            closesocket(listener) // ends `accept`
            for connection in connections { shutdown(connection, Int32(SD_BOTH)) }
        }
    }

    private func serve(_ connection: SOCKET, _ handler: @escaping LoopbackHTTP.Handler) {
        let isAdmitted = lock.withLock {
            guard !isStopped, connections.count < Self.maximumConnections else { return false }
            connections.insert(connection)
            return true
        }
        guard isAdmitted else { closesocket(connection); return }
        var (receive, send): (DWORD, DWORD) = (10_000, 30_000)
        setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &receive, 4)
        setsockopt(connection, SOL_SOCKET, SO_SNDTIMEO, &send, 4)
        let queue = DispatchQueue.global(qos: .userInitiated)
        queue.async { [self] in
            guard let request = Self.read(connection) else { return finish(connection) }
            // Not a thread that waits: a segment can take seconds to make.
            Task {
                let isRead = request.method == "GET" || request.method == "HEAD"
                let answer = LoopbackHTTP.answer(isRead ? await handler(request.path) : .init(status: 405), to: request)
                queue.async { [self] in
                    Self.write(answer, to: connection)
                    finish(connection)
                }
            }
        }
    }

    private static func read(_ connection: SOCKET) -> LoopbackHTTP.Request? {
        var data = Data()
        var buffer = [CChar](repeating: 0, count: 4096)
        while data.count <= LoopbackHTTP.maximumRequestBytes {
            let count = recv(connection, &buffer, Int32(buffer.count), 0)
            guard count > 0 else { return nil }
            buffer.withUnsafeBytes { data.append(contentsOf: $0.prefix(Int(count))) }
            if let end = data.range(of: LoopbackHTTP.headEnd) { return LoopbackHTTP.request(data[..<end.upperBound]) }
        }
        return nil
    }

    private static func write(_ data: Data, to connection: SOCKET) {
        data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = send(connection, bytes.baseAddress!.advanced(by: sent).assumingMemoryBound(to: CChar.self), Int32(min(bytes.count - sent, 1 << 20)), 0)
                guard count > 0 else { return }
                sent += Int(count)
            }
        }
        // The player gets all of it before the connection goes.
        shutdown(connection, Int32(SD_SEND))
    }

    private func finish(_ connection: SOCKET) {
        lock.withLock {
            connections.remove(connection)
            closesocket(connection)
        }
    }
}
#endif
