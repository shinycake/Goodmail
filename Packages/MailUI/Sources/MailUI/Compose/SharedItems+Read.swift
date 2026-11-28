import Foundation
import Synchronization

extension SharedItems {
    /// One read of an item provider, under way: what it found once it is done, and how to stop it. The provider calls
    /// `deliver` once, on a queue of its own, unless the read is cancelled first: a provider told to stop may never
    /// call back, so cancelling ends the read itself, with nothing. `piece()` is awaited once.
    nonisolated final class PieceRead: Sendable {
        private let state = Mutex(State.reading(nil, waiting: nil))

        private enum State {
            /// Still reading, with its progress once the provider gave it, and whoever awaits the piece.
            case reading(Progress?, waiting: CheckedContinuation<Piece?, Never>?)
            case done(Piece?)
            /// Stopped before the provider delivered. Whatever it delivers now is dropped.
            case cancelled
        }

        /// The provider's progress for this read, which cancelling stops. A read cancelled before the provider gave
        /// its progress stops it now.
        func started(_ progress: Progress) {
            let stopped = state.withLock { state in
                switch state {
                case .reading(nil, let waiting):
                    state = .reading(progress, waiting: waiting)
                    return false
                case .cancelled:
                    return true
                case .reading, .done:
                    return false
                }
            }
            if stopped { progress.cancel() }
        }

        func deliver(_ piece: Piece?) {
            let waiting: CheckedContinuation<Piece?, Never>? = state.withLock { state in
                guard case .reading(_, let waiting) = state else { return nil }
                state = .done(piece)
                return waiting
            }
            waiting?.resume(returning: piece)
        }

        func piece() async -> Piece? {
            await withCheckedContinuation { continuation in
                let done: Piece?? = state.withLock { state in
                    switch state {
                    case .reading(let progress, _):
                        state = .reading(progress, waiting: continuation)
                        return nil
                    case .done(let piece):
                        return .some(piece)
                    case .cancelled:
                        return .some(nil)
                    }
                }
                if let done { continuation.resume(returning: done) }
            }
        }

        /// Stops copying the file, which may be a long video or come from iCloud, and ends the read with nothing:
        /// whoever awaits the piece goes on now, whether or not the provider ever calls back.
        func cancel() {
            let stopped: (Progress?, CheckedContinuation<Piece?, Never>?)? = state.withLock { state in
                guard case .reading(let progress, let waiting) = state else { return nil }
                state = .cancelled
                return (progress, waiting)
            }
            guard let (progress, waiting) = stopped else { return }
            progress?.cancel()
            waiting?.resume(returning: nil)
        }
    }
}
