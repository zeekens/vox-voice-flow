import Foundation
import Synchronization

// Each data task has its own receiver. URLSession serializes a task's callbacks,
// so only the cancellation handoff needs to be shared with the caller.
final class BoundedResponse: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let provider: String
    private let limit: Int
    private let continuation: CheckedContinuation<Data, Error>
    private var data = Data()
    private var failure: Error?

    private init(provider: String, limit: Int, continuation: CheckedContinuation<Data, Error>) {
        self.provider = provider
        self.limit = limit
        self.continuation = continuation
    }

    static func load(_ request: URLRequest, session: URLSession, provider: String, limit: Int) async throws -> Data {
        let active = Mutex<URLSessionDataTask?>(nil)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request)
                task.delegate = BoundedResponse(provider: provider, limit: limit, continuation: continuation)
                active.withLock { $0 = task }
                if Task.isCancelled { task.cancel() } else { task.resume() }
            }
        } onCancel: {
            active.withLock { $0 }?.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    private var oversized: VoxError { VoxError("The \(provider) response is too large.") }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if !(200..<300).contains(status) {
            failure = WebService.HTTPFailure(provider: provider, status: status)
        } else if response.expectedContentLength > limit {
            failure = oversized
        } else if response.expectedContentLength > 0 {
            data.reserveCapacity(Int(response.expectedContentLength))
        }
        completionHandler(failure == nil ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard failure == nil else { return }
        // Content-Length can be missing or be the size before decompression.
        guard chunk.count <= limit - data.count else {
            failure = oversized
            dataTask.cancel()
            return
        }
        data.append(chunk)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = failure ?? error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume(returning: data)
        }
    }
}
