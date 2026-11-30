public import Foundation

/// A message the reader sent that asks for an answer, watched until someone answers: after the wait the reader picked
/// without one, the conversation comes back to the reader. The one place a watch moves on is `updated`; a newer
/// message the reader sends in the conversation, or the reader dismissing it, ends it.
public struct ReplyWatch: Hashable, Sendable {
    public enum State: Hashable, Sendable {
        /// Nobody answered yet; it's due at that time.
        case waiting(due: Date)
        /// Nobody answered in time: the reader is reminded.
        case due
    }

    /// What became of a watch as of a time.
    public enum Change: Hashable, Sendable {
        case unchanged
        /// Its time came with no answer.
        case fellDue(ReplyWatch)
        /// Someone else answered, the reader wrote again from anywhere, or the conversation is gone: nothing is left
        /// to watch.
        case ended
    }

    public let thread: ThreadSummary.ID
    public let sentAt: Date
    public let state: State

    public init(thread: ThreadSummary.ID, sentAt: Date, state: State) {
        self.thread = thread
        self.sentAt = sentAt
        self.state = state
    }

    /// What a sent message starts in `thread`: a watch, or `nil` when it doesn't ask for an answer or goes to nobody
    /// who could give one, as only the reader's own addresses or a no-reply address.
    public static func started(
        by draft: Draft, in thread: ThreadSummary.ID, at sentAt: Date, expectation: ReplyExpectation,
        own: Set<String>, wait: Duration
    ) -> ReplyWatch? {
        guard expectation == .expected else { return nil }
        let others = (draft.to + draft.cc).map { $0.address.lowercased() }.filter { !own.contains($0) }
        guard others.contains(where: { !Self.isNoReply($0) }) else { return nil }
        return ReplyWatch(
            thread: thread, sentAt: sentAt,
            state: .waiting(due: sentAt.addingTimeInterval(TimeInterval(wait.components.seconds))))
    }

    /// The watch as of `now`, given the conversation as the list shows it, or `nil` once it's gone: ended once anyone
    /// wrote its latest message after the watched one, due once its time comes. A bounce or a no-reply notice isn't an
    /// answer, so it ends nothing.
    public func updated(latest: ThreadSummary?, now: Date) -> Change {
        guard let latest else { return .ended }
        if latest.date > sentAt, !Self.isAutomated(latest.sender.address) { return .ended }
        guard case .waiting(let due) = state, due <= now else { return .unchanged }
        return .fellDue(ReplyWatch(thread: thread, sentAt: sentAt, state: .due))
    }

    /// Every address the reader sends from, lowercased, which nobody else's answer comes from.
    public static func ownAddresses(_ accounts: [Account]) -> Set<String> {
        Set(accounts.flatMap { [$0.email] + $0.aliases.map(\.address) }.map { $0.lowercased() })
    }

    /// The conversation a sent message landed in, among threads synced since it went: its own when it was a reply,
    /// otherwise the newest one in its account that the reader wrote last under its subject, preferring one whose
    /// latest words open like `words`, the message's own, so two sent under one subject each find theirs. With no
    /// subject only the words tell.
    public static func thread(
        of draft: Draft, words: String, among recent: [ThreadSummary], own: Set<String>
    ) -> ThreadSummary? {
        let mine = recent.filter { $0.id.accountID == draft.accountID && own.contains($0.sender.address.lowercased()) }
        if let threadID = draft.threadID { return mine.first { $0.id.threadID == threadID } }
        let subject = Subject.withoutPrefixes(draft.subject).lowercased()
        let titled = mine.filter { Subject.withoutPrefixes($0.subject).lowercased() == subject }
        let opening = Self.opening(of: words)
        let alike = titled.filter { thread in
            let snippet = Self.opening(of: thread.snippet)
            let length = min(opening.count, snippet.count)
            return length >= 8 && opening.prefix(length) == snippet.prefix(length)
        }
        if let thread = alike.max(by: { $0.date < $1.date }) { return thread }
        return subject.isEmpty ? nil : titled.max { $0.date < $1.date }
    }

    /// The first letters and digits of some words, lowercased, which a list snippet and a message's text share.
    private static func opening(of words: String) -> String {
        String(words.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(40))
    }

    /// An address that sends mail nobody wrote: a no-reply address, or the mail system returning a message.
    static func isAutomated(_ address: String) -> Bool {
        let local = (address.split(separator: "@").first.map(String.init) ?? address).lowercased()
            .replacing(/[-_.]/, with: "")
        return isNoReply(address.lowercased()) || local == "mailerdaemon" || local == "postmaster"
    }

    /// An address that says nobody reads its mail.
    static func isNoReply(_ address: String) -> Bool {
        let local = (address.split(separator: "@").first.map(String.init) ?? address).replacing(/[-_.]/, with: "")
        return local.hasPrefix("noreply") || local.hasPrefix("donotreply")
    }
}
