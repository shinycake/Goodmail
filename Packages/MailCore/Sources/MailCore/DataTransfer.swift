import Foundation
import Synchronization

#if canImport(FoundationNetworking)
    import FoundationNetworking  // URLSession on Linux
#endif

/// One request through a completion-handler data task, awaited.
///
/// The SDK's async `URLSession.data(for:delegate:)` crashed TestFlight build 10022 (EXC_BAD_ACCESS in
/// `objc_release`) as it freed its own cancellation state at the end of a request, while three Outlook prefetch
/// requests were finishing at once. Nothing of the app's touches that state, so the app no longer goes through it.
///
/// Here the task's completion handler is the only thing that resumes the caller, and URLSession calls it exactly once
/// per task, cancelled or not. Cancelling the caller only cancels the task, which then answers `URLError.cancelled`,
/// as the SDK's bridge did.
final class DataTransfer: Sendable {
    private enum State {
        /// The caller hasn't made the task yet.
        case starting
        case running(URLSessionDataTask)
        /// The caller was cancelled. A task made after this is cancelled as soon as it starts.
        case cancelled
    }

    private let state = Mutex(State.starting)

    private init() {}

    static func run(_ request: URLRequest, in session: URLSession) async throws -> (Data, HTTPURLResponse) {
        let transfer = DataTransfer()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request) { data, response, error in
                    continuation.resume(with: outcome(data: data, response: response, error: error))
                }
                transfer.start(task)
            }
        } onCancel: {
            transfer.cancel()
        }
    }

    /// What a finished task answers: its error, or its body (empty when there was none) with its HTTP response.
    private static func outcome(data: Data?, response: URLResponse?, error: (any Error)?) -> Result<
        (Data, HTTPURLResponse), any Error
    > {
        if let error { return .failure(error) }
        guard let http = response as? HTTPURLResponse else { return .failure(URLError(.badServerResponse)) }
        return .success((data ?? Data(), http))
    }

    /// Resumes `task`, under the lock so that `running` always means resumed. `resume` never calls the completion
    /// handler before it returns.
    private func start(_ task: URLSessionDataTask) {
        let cancelled = state.withLock { state in
            switch state {
            case .starting:
                task.resume()
                state = .running(task)
                return false
            case .cancelled:
                return true
            case .running:
                preconditionFailure("A transfer starts one task")
            }
        }
        if cancelled {
            task.resume()
            task.cancel()
        }
    }

    private func cancel() {
        let task: URLSessionDataTask? = state.withLock { state in
            switch state {
            case .starting, .cancelled:
                state = .cancelled
                return nil
            case .running(let task):
                state = .cancelled
                return task
            }
        }
        task?.cancel()
    }
}
