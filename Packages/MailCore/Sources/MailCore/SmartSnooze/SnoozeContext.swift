public import Foundation

/// The part of a conversation smart snooze reads: its latest message's own words, without the history it quotes or
/// its signature, and when it was sent, which "tomorrow" and "next Tuesday" are reckoned from.
public struct SnoozeContext: Equatable, Sendable {
    /// Which conversation, at which message: a newer message makes a new key, so a reading never outlives the
    /// words it read.
    public struct Key: Hashable, Sendable {
        public var thread: ThreadSummary.ID
        public var message: Message.ID

        public init(thread: ThreadSummary.ID, message: Message.ID) {
            self.thread = thread
            self.message = message
        }
    }

    /// The most of the message's words read, which keeps a model's prompt small; a model trims further to fit.
    public static let longest = 6000

    public var key: Key
    public var subject: String
    public var sender: String
    public var text: String
    public var sent: Date

    public init(key: Key, subject: String, sender: String, text: String, sent: Date) {
        self.key = key
        self.subject = subject
        self.sender = sender
        self.text = text
        self.sent = sent
    }

    /// The latest message of `messages`, `nil` when there is none.
    public init?(thread: ThreadSummary.ID, messages: [Message]) {
        guard let latest = messages.max(by: { $0.date < $1.date }) else { return nil }
        let words = ReplyText(body: latest.body).text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(
            key: Key(thread: thread, message: latest.id), subject: latest.subject,
            sender: latest.from.displayName,
            text: String(words.prefix(Self.longest)), sent: latest.date)
    }
}
