import Foundation
public import MailCore

/// Search by meaning beside a search (`RelatedWords`): once typing pauses, Apple's model suggests words the mail
/// sought may hold instead, and the store's threads holding any of them follow. The list shows them apart from the
/// word search's, marked as Apple Intelligence's, and leaves out those the word search found too.
public final class RelatedSearch {
    /// The store's threads holding any of the words.
    public typealias Local = ([String]) -> AsyncThrowingStream<[ThreadSummary], any Error>

    private let widener: any QueryWidener
    /// Whether the reader has search by meaning on, asked on each search so turning it off takes effect at once.
    private let isOn: () -> Bool
    private let local: Local
    private let pause: Duration
    /// The words of the search being widened, or nil when it can't be.
    private var widened: String?
    /// Where widening the search stands. Only `replace(with:)` changes it.
    private var state = State.idle
    /// The threads last found, for a reader that starts after they came.
    private var found: [ThreadSummary] = []
    private var continuation: AsyncThrowingStream<[ThreadSummary], any Error>.Continuation?

    nonisolated private enum State {
        case idle
        /// Waiting for typing to pause, then for the model's words.
        case widening(Task<Void, Never>)
        /// Following the store's threads holding the model's words.
        case following([String], Task<Void, Never>)

        var task: Task<Void, Never>? {
            switch self {
            case .idle: nil
            case .widening(let task), .following(_, let task): task
            }
        }
    }

    public init(
        widener: any QueryWidener, isOn: @escaping () -> Bool = { SearchByMeaning.isOn }, local: @escaping Local,
        pause: Duration = .milliseconds(600)
    ) {
        self.widener = widener
        self.isOn = isOn
        self.local = local
        self.pause = pause
    }

    deinit {
        state.task?.cancel()
    }

    /// The related threads for the current search, updated as it changes. One reader at a time: a new call ends the
    /// last.
    public func results() -> AsyncThrowingStream<[ThreadSummary], any Error> {
        continuation?.finish()
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: [ThreadSummary].self)
        self.continuation = continuation
        continuation.yield(found)
        return stream
    }

    /// Widens `query` once typing pauses, dropping what an earlier search found at once.
    public func update(_ query: SearchQuery) {
        let text = isOn() ? RelatedWords.widenable(query) : nil
        guard text != widened else { return }
        widened = text
        show([])
        guard let text else { return replace(with: .idle) }
        let widening = Task { [weak self, widener, pause] in
            guard (try? await Task.sleep(for: pause)) != nil else { return }
            let words = RelatedWords.cleaned(await widener.words(for: text), besides: text)
            guard !Task.isCancelled else { return }
            self?.follow(words)
        }
        replace(with: .widening(widening))
    }

    /// The one place `state` changes; the task it held stops.
    private func replace(with new: State) {
        let old = state
        state = new
        old.task?.cancel()
    }

    private func follow(_ words: [String]) {
        guard !words.isEmpty else { return replace(with: .idle) }
        let stream = local(words)
        let following = Task { [weak self] in
            do {
                for try await threads in stream {
                    guard !Task.isCancelled else { return }
                    self?.show(threads)
                }
            } catch {
                // The word search stands alone.
                guard !Task.isCancelled else { return }
                self?.show([])
            }
        }
        replace(with: .following(words, following))
    }

    private func show(_ threads: [ThreadSummary]) {
        found = threads
        continuation?.yield(threads)
    }
}
