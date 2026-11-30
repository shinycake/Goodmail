public import Foundation

/// A message the reader sent that asks for an answer, watched until someone answers: after `ReplyWatch.wait` without
/// one, the conversation comes back to the reader. The one place a watch moves between its states is `updated`.
public struct ReplyWatch: Hashable, Sendable {
    public enum State: Hashable, Sendable {
        /// Nobody answered yet; it's due at that time.
        case waiting(due: Date)
        /// Nobody answered in time: the reader is reminded.
        case due
        /// Someone else wrote in the conversation after it.
        case answered
        /// The reader cleared the reminder.
        case dismissed
    }

    public let thread: ThreadSummary.ID
    /// The sent message, which a newer one the reader sends in the same conversation replaces.
    public let sent: Message.ID
    public let sentAt: Date
    public let state: State

    public init(thread: ThreadSummary.ID, sent: Message.ID, sentAt: Date, state: State) {
        self.thread = thread
        self.sent = sent
        self.sentAt = sentAt
        self.state = state
    }

    /// Three days, which Settings changes.
    public static let defaultWait: Duration = .seconds(3 * 24 * 3600)

    /// What a sent message starts: a watch, or `nil` when it doesn't ask for an answer or goes to nobody who could
    /// give one, as only the reader's own addresses or a no-reply address.
    public static func started(
        by message: Message, expectation: ReplyExpectation, own: Set<String>, wait: Duration
    ) -> ReplyWatch? {
        guard expectation == .expected else { return nil }
        let others = (message.to + message.cc).map { $0.address.lowercased() }.filter { !own.contains($0) }
        guard others.contains(where: { !Self.isNoReply($0) }) else { return nil }
        let thread = ThreadSummary.ID(accountID: message.id.accountID, threadID: message.threadID)
        return ReplyWatch(
            thread: thread, sent: message.id, sentAt: message.date,
            state: .waiting(due: message.date.addingTimeInterval(TimeInterval(wait.components.seconds))))
    }

    /// The watch as of `now`, given the conversation's messages: answered by anyone else's newer message, due once its
    /// time comes. Answered and dismissed stay as they are.
    public func updated(conversation: [Message], own: Set<String>, now: Date) -> ReplyWatch {
        let answered = conversation.contains { $0.date > sentAt && !own.contains($0.from.address.lowercased()) }
        let next: State
        switch state {
        case .answered, .dismissed:
            return self
        case .waiting, .due:
            if answered {
                next = .answered
            } else if case .waiting(let due) = state, due <= now {
                next = .due
            } else {
                return self
            }
        }
        return ReplyWatch(thread: thread, sent: sent, sentAt: sentAt, state: next)
    }

    /// The reader cleared it.
    public var dismissed: ReplyWatch {
        ReplyWatch(thread: thread, sent: sent, sentAt: sentAt, state: .dismissed)
    }

    /// An address that says nobody reads its mail.
    static func isNoReply(_ address: String) -> Bool {
        let local = address.split(separator: "@").first.map(String.init) ?? address
        return local.replacing(/[-_.]/, with: "").hasPrefix("noreply")
            || local.replacing(/[-_.]/, with: "").hasPrefix("donotreply")
    }
}
