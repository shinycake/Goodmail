public import MailCore

/// The Inbox's batch suggestions on mail the reader is done with (`InboxSuggestions`, ADR-058): what the store offers,
/// and how the list puts conversations aside so they aren't offered again.
public struct InboxSuggestionsFeed {
    /// Each change to what's offered, most worth it first.
    let suggestions: () -> AsyncThrowingStream<[InboxSuggestion], any Error>
    /// Keeps the conversations out of the suggestions until a new message comes; the store's change takes them out.
    let putAside: ([ThreadSummary]) -> Void
    /// Leaves the mailing list the newest of the conversations came from, opening its page when it wants one.
    let unsubscribe: ([ThreadSummary]) -> Void

    public init(
        suggestions: @escaping () -> AsyncThrowingStream<[InboxSuggestion], any Error>,
        putAside: @escaping ([ThreadSummary]) -> Void,
        unsubscribe: @escaping ([ThreadSummary]) -> Void
    ) {
        self.suggestions = suggestions
        self.putAside = putAside
        self.unsubscribe = unsubscribe
    }
}
