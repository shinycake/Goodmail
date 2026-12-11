public import Foundation
public import MailCore

/// The Inbox's batch suggestions on mail the reader is done with (`InboxSuggestions`, ADR-058): what the store offers,
/// how the list puts conversations aside so they aren't offered again, and how a pile leaves its mailing list.
public struct InboxSuggestionsFeed {
    /// Each change to what's offered, most worth it first.
    let suggestions: () -> AsyncThrowingStream<[InboxSuggestion], any Error>
    /// Keeps the conversations out of the suggestions until a new message comes; the store's change takes them out.
    let putAside: ([ThreadSummary]) -> Void
    /// The messages of a conversation kept on this device, oldest first.
    let messages: (ThreadSummary.ID) async throws -> [Message]
    /// Asks a mailing list to stop sending to the account.
    let unsubscribe: (Unsubscribe, AccountID) async throws -> ListUnsubscriber.Outcome
    /// Opens a list's page, where the reader finishes leaving it.
    let openURL: (URL) -> Void
    /// The lists the reader has left, so their mail stops offering Unsubscribe.
    let lists: UnsubscribedLists

    public init(
        suggestions: @escaping () -> AsyncThrowingStream<[InboxSuggestion], any Error>,
        putAside: @escaping ([ThreadSummary]) -> Void,
        messages: @escaping (ThreadSummary.ID) async throws -> [Message],
        unsubscribe: @escaping (Unsubscribe, AccountID) async throws -> ListUnsubscriber.Outcome,
        openURL: @escaping (URL) -> Void
    ) {
        self.init(
            suggestions: suggestions, putAside: putAside, messages: messages, unsubscribe: unsubscribe,
            openURL: openURL, lists: UnsubscribedLists())
    }

    init(
        suggestions: @escaping () -> AsyncThrowingStream<[InboxSuggestion], any Error>,
        putAside: @escaping ([ThreadSummary]) -> Void,
        messages: @escaping (ThreadSummary.ID) async throws -> [Message],
        unsubscribe: @escaping (Unsubscribe, AccountID) async throws -> ListUnsubscriber.Outcome,
        openURL: @escaping (URL) -> Void,
        lists: UnsubscribedLists
    ) {
        self.suggestions = suggestions
        self.putAside = putAside
        self.messages = messages
        self.unsubscribe = unsubscribe
        self.openURL = openURL
        self.lists = lists
    }
}
