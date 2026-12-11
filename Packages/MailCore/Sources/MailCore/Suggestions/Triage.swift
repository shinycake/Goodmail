public import Foundation

/// What the Inbox's suggestions know of one conversation: facts its latest message gives by rules, and what Apple's
/// model said of it, both for the conversation's date when it was read (`InboxSuggestions`, ADR-058).
public struct Triage: Hashable, Sendable {
    public var facts: Facts
    public var reading: Reading

    public init(facts: Facts, reading: Reading) {
        self.facts = facts
        self.reading = reading
    }

    /// What rules alone tell of a conversation's latest message.
    public struct Facts: Hashable, Sendable {
        /// Whether someone wrote to the reader, or a list or shop did (`MessageOrigin`).
        public var origin: MessageOrigin
        /// Whether it carries a one-time code (`OneTimeCode`).
        public var hasCode: Bool
        /// When the last thing it books ends, from its schema.org markup, or `nil` when it books nothing.
        public var bookingEnds: Date?
        /// Whether the reader wrote in the conversation, which keeps it out of every suggestion.
        public var readerWrote: Bool
        /// Whether its sender's address is a machine's, as `no-reply@` or `alerts@`: a service's notice, even with
        /// no unsubscribe link (`Triage.Facts.looksAutomated`).
        public var isAutomated: Bool
        /// What its subject says it is, when it names a receipt or a delivery.
        public var subjectSays: SubjectSays?

        public init(
            origin: MessageOrigin, hasCode: Bool = false, bookingEnds: Date? = nil, readerWrote: Bool = false,
            isAutomated: Bool = false, subjectSays: SubjectSays? = nil
        ) {
            self.origin = origin
            self.hasCode = hasCode
            self.bookingEnds = bookingEnds
            self.readerWrote = readerWrote
            self.isAutomated = isAutomated
            self.subjectSays = subjectSays
        }

        /// Whether a list, a shop or a service sent it, by its unsubscribe link or its sender's address.
        public var isFromAMachine: Bool { origin == .bulk || isAutomated }

        /// Whether Apple's model has anything to add: not for the reader's own conversations, which the rules keep out.
        /// A code is read too, so the model can keep a booking's reference out of a Delete.
        public var wantsReading: Bool { !readerWrote }
    }

    /// What a subject says a message is, for mail the model can't read (`SubjectSays.init?(subject:)`).
    public enum SubjectSays: String, CaseIterable, Sendable {
        /// A receipt, an invoice, or an order's or a payment's confirmation.
        case receipt
        /// A parcel that came.
        case delivered
    }

    /// What Apple's model said of a conversation.
    public enum Reading: Hashable, Sendable {
        /// Waiting for the model.
        case pending
        /// The model isn't asked: the rules settle it.
        case skipped
        /// The model couldn't say: its language isn't one the model reads, it declined, or it failed. Not asked again.
        case none
        case answered(Kind, Standing)
    }

    /// What kind of mail Apple's model reads a conversation's latest message as.
    public enum Kind: String, CaseIterable, Sendable {
        case newsletter, promotion, receipt, shipping, event, signInCode, notification, personal, other
    }

    /// Whether the reader still has anything to do with it, as Apple's model reads it.
    public enum Standing: String, CaseIterable, Sendable {
        /// The reader is asked to answer, decide, pay or act.
        case needsReader
        /// It tells the reader something, and asks nothing.
        case informational
        /// What it's about is over: delivered, paid, happened, expired.
        case finished
    }

    /// What reading a conversation by Apple's model came to: an answer, none, or not now.
    public enum Outcome: Hashable, Sendable {
        case answered(Kind, Standing)
        /// Its language isn't one the model reads, it declined, or it failed: kept, so it isn't read again.
        case none
        /// The model is loading, busy or off: read again at a later pass.
        case later

        /// What a request that failed comes to, as for a gist.
        public init(_ failure: SenseFailure) {
            switch Gist.Outcome(failure) {
            case .none, .line: self = .none
            case .later: self = .later
            }
        }
    }
}

/// Reads a conversation's latest message for what kind of mail it is and whether the reader still needs it.
public protocol TriageReader: Sendable {
    func triage(of message: Message) async -> Triage.Outcome
}

extension Triage {
    /// A conversation in the Inbox whose latest message wants reading by rules: every message of it is stored, so the
    /// newest stored is its latest.
    public struct Candidate: Sendable {
        public let thread: ThreadSummary.ID
        /// The conversation's date when it was read, which the triage describes while it stays the same.
        public let date: Date
        public let latest: Message
        /// Whether the reader wrote in it.
        public let readerWrote: Bool

        public init(thread: ThreadSummary.ID, date: Date, latest: Message, readerWrote: Bool) {
            self.thread = thread
            self.date = date
            self.latest = latest
            self.readerWrote = readerWrote
        }
    }

    /// A conversation read by rules and waiting for Apple's model, with its latest message.
    public struct Pending: Sendable {
        public let thread: ThreadSummary.ID
        public let date: Date
        public let latest: Message

        public init(thread: ThreadSummary.ID, date: Date, latest: Message) {
            self.thread = thread
            self.date = date
            self.latest = latest
        }
    }

    /// What the rules made of one conversation, for the date it was read at.
    public struct Ruled: Hashable, Sendable {
        public let thread: ThreadSummary.ID
        public let date: Date
        public let facts: Facts

        public init(thread: ThreadSummary.ID, date: Date, facts: Facts) {
            self.thread = thread
            self.date = date
            self.facts = facts
        }
    }

    /// What Apple's model made of one conversation, for the date it was read at.
    public struct Read: Hashable, Sendable {
        public let thread: ThreadSummary.ID
        public let date: Date
        public let outcome: Outcome

        public init(thread: ThreadSummary.ID, date: Date, outcome: Outcome) {
            self.thread = thread
            self.date = date
            self.outcome = outcome
        }
    }
}
