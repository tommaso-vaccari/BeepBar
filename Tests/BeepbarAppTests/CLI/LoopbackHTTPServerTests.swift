import Darwin
import Foundation
import os
import Testing
@testable import BeepbarApp

/// Issue #414: an accepted socket must be closed even when the server is released while the
/// handler renders the response. Driven by gates the test controls; never a wait on the clock.
@Suite struct LoopbackHTTPServerTests {
    /// One-shot gate: the handler parks in `enter`, the test sees it with `waitUntilEntered`
    /// and lets it go with `open`.
    private final class Gate: @unchecked Sendable {
        private struct State {
            var entered: CheckedContinuation<Void, Never>?
            var release: CheckedContinuation<Void, Never>?
            var didEnter = false
            var released = false
        }
        private let lock = OSAllocatedUnfairLock(initialState: State())
        func enter() async {
            let waiter = lock.withLock { state -> CheckedContinuation<Void, Never>? in
                state.didEnter = true
                defer { state.entered = nil }
                return state.entered
            }
            waiter?.resume()
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = lock.withLock { state -> Bool in
                    if state.released { return true }
                    state.release = continuation
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }
        func waitUntilEntered() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = lock.withLock { state -> Bool in
                    if state.didEnter { return true }
                    state.entered = continuation
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }
        func open() {
            let waiter = lock.withLock { state -> CheckedContinuation<Void, Never>? in
                state.released = true
                defer { state.release = nil }
                return state.release
            }
            waiter?.resume()
        }
    }

    /// Receives every descriptor the server releases; the test awaits it instead of sleeping.
    private final class Closed: @unchecked Sendable {
        private struct State {
            var fds: [Int32] = []
            var waiter: CheckedContinuation<Void, Never>?
        }
        private let lock = OSAllocatedUnfairLock(initialState: State())
        var fds: [Int32] { lock.withLock { $0.fds } }
        func record(_ fd: Int32) {
            // Really close it, as production does, then report.
            Darwin.close(fd)
            let waiter = lock.withLock { state -> CheckedContinuation<Void, Never>? in
                state.fds.append(fd)
                defer { state.waiter = nil }
                return state.waiter
            }
            waiter?.resume()
        }
        /// Returns when a descriptor was released, or when the test's time limit cancels the task
        /// (a leaked socket then fails the count check instead of hanging the run).
        func waitForFirst() async {
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    let resumeNow = lock.withLock { state -> Bool in
                        if !state.fds.isEmpty || Task.isCancelled { return true }
                        state.waiter = continuation
                        return false
                    }
                    if resumeNow { continuation.resume() }
                }
            } onCancel: {
                let waiter = lock.withLock { state -> CheckedContinuation<Void, Never>? in
                    defer { state.waiter = nil }
                    return state.waiter
                }
                waiter?.resume()
            }
        }
    }

    private func connect(to port: UInt16) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        try #require(fd >= 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        try #require(result == 0)
        return fd
    }

    @Test(.timeLimit(.minutes(1)))
    func aReleasedServerStillClosesTheAcceptedSocket() async throws {
        let gate = Gate()
        let closed = Closed()
        var server: LoopbackHTTPServer? = try LoopbackHTTPServer(closeDescriptor: { closed.record($0) }) { _ in
            await gate.enter()
            return .init(status: 200, contentType: "text/plain", body: Data("ok".utf8))
        }
        weak let weakServer = server
        let client = try connect(to: try #require(server?.port))
        defer { Darwin.close(client) }
        let request = Data("GET /x HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8)
        _ = request.withUnsafeBytes { Darwin.send(client, $0.baseAddress, $0.count, 0) }
        await gate.waitUntilEntered()  // the request is being rendered

        server = nil  // the session stops or switches: the server goes away mid-request
        // The queue block that started the request may still hold the server for a moment after
        // the handler was entered (under load, that moment is long): let it finish by yielding,
        // not by waiting for a time.
        var yields = 0
        while weakServer != nil, yields < 1_000_000 {
            await Task.yield()
            yields += 1
        }
        #expect(weakServer == nil)
        gate.open()  // the render finishes after the server is gone

        await closed.waitForFirst()
        #expect(closed.fds.count == 1)
    }
}
