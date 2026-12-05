import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Creates an interruptible streaming request without adding a hop on received chunks.
protocol HTTPReceiver: URLSessionDataDelegate {
    func accepts(_ response: URLResponse) -> Bool
    func shouldStop(after data: Data) -> Bool
    func complete(with error: Error?)
}

protocol HTTPTransport: Sendable {
    func makeTask(request: URLRequest, delegate: any HTTPReceiver) -> any HTTPTransportTask
}

protocol HTTPTransportTask: Sendable {
    func resume()
    func cancel()
}

extension URLSessionDataTask: HTTPTransportTask {}

/// Production transport preserves the session's configuration and delegates.
struct URLSessionHTTPTransport: HTTPTransport {
    let session: URLSession

    func makeTask(request: URLRequest, delegate: any HTTPReceiver) -> any HTTPTransportTask {
        let task = session.dataTask(with: request)
#if canImport(FoundationNetworking)
        if let router = session.delegate as? StreamingSessionDelegate {
            router.register(delegate, for: task)
            return RoutedTask(task: task, queue: session.delegateQueue)
        } else {
            task.delegate = delegate
        }
#else
        task.delegate = delegate
#endif
        return task
    }
}

#if canImport(FoundationNetworking)
/// Foundation processes redirect completion asynchronously. Serialize cancellation with its
/// redirect delegate so a completion cannot arrive after cancellation tore down the transfer.
private struct RoutedTask: HTTPTransportTask {
    let task: URLSessionDataTask
    let queue: OperationQueue
    func resume() { task.resume() }
    func cancel() { queue.addOperation { task.cancel() } }
}

/// Corelibs Foundation delivers streaming events to the session delegate. Register before
/// resume, and remove the receiver on completion. Forward chunks inline without copying them.
final class StreamingSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var receivers: [Int: any URLSessionDataDelegate] = [:]

    func register(_ receiver: any URLSessionDataDelegate, for task: URLSessionTask) {
        lock.withLock { receivers[task.taskIdentifier] = receiver }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let receiver = lock.withLock({ receivers[dataTask.taskIdentifier] }) else {
            completionHandler(.cancel)
            return
        }
        receiver.urlSession(session, dataTask: dataTask, didReceive: response) { disposition in
            if disposition == .cancel { dataTask.cancel() }
            completionHandler(disposition)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let receiver = lock.withLock { receivers[dataTask.taskIdentifier] }
        receiver?.urlSession(session, dataTask: dataTask, didReceive: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let receiver = lock.withLock { receivers.removeValue(forKey: task.taskIdentifier) }
        receiver?.urlSession(session, task: task, didCompleteWithError: error)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard task.state != .canceling, task.state != .completed else { return }
        completionHandler(nil)
    }
}
#endif
