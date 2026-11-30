public import Foundation

/// A message the reader sent that asks for an answer, watched until someone answers: after `ReplyWatch.defaultWait`
/// without one, the conversation comes back to the reader. The one place a watch moves between its states is
/// `updated`; a newer message the reader sends in the conversation replaces it.
public struct ReplyWatch: Hashable, Sendable {
    public enum State: Hashable, Sendable {
        /// Nobody answered yet; it's due at that time.
        case waiting(due: Date)
        /// Nobody answered in time: the reader is reminded.
        case due
        /// Someone else wrote in the conversation after it.
        case answered
        /// The reader wrote in the conversation again, from anywhere, so the newer message is what counts.
        case replaced
        /// The reader cleared the reminder.
        case dismissed
    }

    public let thread: ThreadSummary.ID
    public let sentAt: Date
    public let state: State

    public init(thread: ThreadSummary.ID, sentAt: Date, state: State) {
        self.thread = thread
        self.sentAt = sentAt
        self.state = state
    }

    /// Three days, which Settings changes.
    public static let defaultWait: Duration = .seconds(3 * 24 * 3600)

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

    /// The watch as of `now`, given the conversation as the list shows it: answered once someone else wrote its latest
    /// message after the watched one, replaced once the reader did, due once its time comes. An ended watch stays as
    /// it is.
    public func updated(latest: ThreadSummary, own: Set<String>, now: Date) -> ReplyWatch {
        let newer = latest.date > sentAt
        let mine = own.contains(latest.sender.address.lowercased())
        let next: State
        switch state {
        case .answered, .replaced, .dismissed:
            return self
        case .waiting, .due:
            if newer && !mine {
                next = .answered
            } else if newer {
                next = .replaced
            } else if case .waiting(let due) = state, due <= now {
                next = .due
            } else {
                return self
            }
        }
        return ReplyWatch(thread: thread, sentAt: sentAt, state: next)
    }

    /// The reader cleared it.
    public var dismissed: ReplyWatch {
        ReplyWatch(thread: thread, sentAt: sentAt, state: .dismissed)
    }

    /// Every address the reader sends from, lowercased, which nobody else's answer comes from.
    public static func ownAddresses(_ accounts: [Account]) -> Set<String> {
        Set(accounts.flatMap { [$0.email] + $0.aliases.map(\.address) }.map { $0.lowercased() })
    }

    /// The conversation a sent message landed in, among threads synced since it went: its own when it was a reply,
    /// otherwise the newest one in its account that the reader wrote last under its subject.
    public static func thread(of draft: Draft, among recent: [ThreadSummary], own: Set<String>) -> ThreadSummary? {
        let mine = recent.filter { $0.id.accountID == draft.accountID && own.contains($0.sender.address.lowercased()) }
        if let threadID = draft.threadID { return mine.first { $0.id.threadID == threadID } }
        let subject = Subject.withoutPrefixes(draft.subject).lowercased()
        return mine.filter { Subject.withoutPrefixes($0.subject).lowercased() == subject }.max { $0.date < $1.date }
    }

    /// An address that says nobody reads its mail.
    static func isNoReply(_ address: String) -> Bool {
        let local = (address.split(separator: "@").first.map(String.init) ?? address).replacing(/[-_.]/, with: "")
        return local.hasPrefix("noreply") || local.hasPrefix("donotreply")
    }
}
