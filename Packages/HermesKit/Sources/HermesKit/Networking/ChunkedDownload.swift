import Foundation
import Synchronization

/// A response body read in the chunks the network hands over, for replies that stream (a turn's
/// events) or that stop at a cap (media). `URLSession.AsyncBytes` handed these over one byte at a
/// time, an async step per byte, which cost more than the parsing behind it.
///
/// The task gets its own delegate for the response and the body only. Redirects, challenges and
/// metrics aren't answered here, so URLSession still asks the session's delegate for them:
/// `SameOriginRedirects` keeps every request on the server it was asked of.
struct ChunkedDownload: Sendable {
    let response: URLResponse
    let body: Body
    private let task: URLSessionDataTask

    /// Starts the request and returns once the response's head arrives. A request that fails
    /// before that throws its `URLError`, as `session.bytes(for:)` did.
    static func open(_ request: URLRequest, in session: URLSession) async throws -> ChunkedDownload {
        let receiver = Receiver()
        let task = session.dataTask(with: request)
        task.delegate = receiver
        let response = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                receiver.awaitResponse(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        return ChunkedDownload(response: response, body: Body(chunks: receiver.chunks), task: task)
    }

    /// Stops the transfer. Callers defer it, so a read that stops early (a cap, an error answer
    /// read far enough) closes its connection; after the body ended it does nothing.
    func cancel() {
        task.cancel()
    }

    /// The body's chunks, in order. A read whose task was cancelled throws `CancellationError`
    /// rather than ending as if the body were whole.
    struct Body: AsyncSequence, Sendable {
        typealias Element = Data
        fileprivate let chunks: AsyncThrowingStream<Data, any Error>

        func makeAsyncIterator() -> Iterator {
            Iterator(base: chunks.makeAsyncIterator())
        }

        struct Iterator: AsyncIteratorProtocol {
            fileprivate var base: AsyncThrowingStream<Data, any Error>.Iterator

            mutating func next() async throws -> Data? {
                guard let chunk = try await base.next() else {
                    try Task.checkCancellation()
                    return nil
                }
                return chunk
            }
        }
    }

    /// The task's delegate. URLSession calls it on the session's serial delegate queue; the lock
    /// covers the hand-off with `open`, which may run elsewhere.
    private final class Receiver: NSObject, URLSessionDataDelegate, Sendable {
        let chunks: AsyncThrowingStream<Data, any Error>
        private let sink: AsyncThrowingStream<Data, any Error>.Continuation
        private let state = Mutex(State())

        private struct State {
            var waiting: CheckedContinuation<URLResponse, any Error>?
            /// How the request ended before `open` started waiting, if it did.
            var early: Result<URLResponse, any Error>?
        }

        override init() {
            (chunks, sink) = AsyncThrowingStream.makeStream(of: Data.self)
            super.init()
        }

        func awaitResponse(_ continuation: CheckedContinuation<URLResponse, any Error>) {
            let early = state.withLock { state -> Result<URLResponse, any Error>? in
                if let early = state.early { return early }
                state.waiting = continuation
                return nil
            }
            if let early { continuation.resume(with: early) }
        }

        private func answer(_ result: Result<URLResponse, any Error>) {
            let waiting = state.withLock { state -> CheckedContinuation<URLResponse, any Error>? in
                guard let waiting = state.waiting else {
                    if state.early == nil { state.early = result }
                    return nil
                }
                state.waiting = nil
                state.early = result
                return waiting
            }
            waiting?.resume(with: result)
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            completionHandler(.allow)
            answer(.success(response))
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            sink.yield(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            if let error {
                answer(.failure(error))
                sink.finish(throwing: error)
            } else {
                // A response always comes before a clean finish; this only covers a broken stack.
                answer(.failure(URLError(.badServerResponse)))
                sink.finish()
            }
        }
    }
}
