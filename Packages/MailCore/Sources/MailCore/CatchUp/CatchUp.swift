import Foundation

/// The card a long conversation opens with when several messages came since the reader last read it: what they said,
/// from Apple's model, or who wrote them when no model can say. It sits above the first of them.
public enum CatchUp: Equatable, Sendable {
    /// No card: too few new messages, the reader dismissed it, or Catch Up is off.
    case hidden
    /// Reading the new messages.
    case reading(NewMessages)
    /// What they said, each point naming who said it.
    case summarized(NewMessages, points: [Point])
    /// Who wrote them, when no model can say what they said: off, a language it doesn't read, or it declined.
    case counted(NewMessages)

    /// The messages that came since the reader last read the conversation.
    public struct NewMessages: Equatable, Sendable {
        /// The first of them, which the card sits above.
        public let first: Message.ID
        public let ids: [Message.ID]
        /// Who wrote them, each once, in the order they first wrote.
        public let senders: [String]

        public var count: Int { ids.count }
    }

    public struct Point: Equatable, Sendable {
        public let who: String
        public let said: String

        public init(who: String, said: String) {
            self.who = who
            self.said = said
        }
    }

    /// The fewest new messages that open with a card: two read in a moment.
    public static let fewest = 3

    /// The messages since the reader last read the conversation: the unread ones from the first unread on, leaving out
    /// the reader's own (`own`, lowercased). `nil` when there are fewer than `fewest`.
    public static func newMessages(in messages: [Message], own: Set<String>) -> NewMessages? {
        guard let start = messages.firstIndex(where: \.isUnread) else { return nil }
        let new = messages[start...].filter { $0.isUnread && !own.contains($0.from.address.lowercased()) }
        guard new.count >= fewest, let first = new.first else { return nil }
        var senders: [String] = []
        for message in new where !senders.contains(message.from.displayName) {
            senders.append(message.from.displayName)
        }
        return NewMessages(first: first.id, ids: new.map(\.id), senders: senders)
    }

    /// The most of each message, and of them all, that the model reads.
    public static let mostPerMessage = 1500
    public static let mostCharacters = 7000

    /// What the model reads of the new messages.
    public struct Transcript: Equatable, Sendable {
        /// Each message's sender and new words, oldest first.
        public let text: String
        /// Their words alone, which say what language they're in: the senders' labels would make short Hebrew
        /// messages look English.
        public let words: String
    }

    /// Each new message's sender and new words, each cut to `mostPerMessage`, newest kept first and the oldest left
    /// out when they'd pass `mostCharacters` together, with any tag that could end the prompt's quote taken out.
    public static func transcript(of new: NewMessages, in messages: [Message]) -> Transcript {
        let ids = Set(new.ids)
        var parts: [(sender: String, words: String)] = []
        var total = 0
        for message in messages.reversed() where ids.contains(message.id) {
            let text = Gist.fenced(ReplyText(body: message.body).text.trimmingCharacters(in: .whitespacesAndNewlines))
            let words = String(text.prefix(mostPerMessage))
            let sender = Gist.fenced(message.from.displayName)
            guard total + sender.count + words.count <= mostCharacters || parts.isEmpty else { break }
            total += sender.count + words.count
            parts.insert((sender, words), at: 0)
        }
        return Transcript(
            text: parts.map { "From \($0.sender):\n\($0.words)" }.joined(separator: "\n\n"),
            words: parts.map(\.words).joined(separator: "\n\n"))
    }

    /// The model's points that name someone who wrote one of the new messages, by their name or address: a point an
    /// email put in someone else's mouth, as "IT Department", is left out.
    public static func attributed(_ points: [Point], to new: NewMessages) -> [Point] {
        let senders = new.senders.map { $0.lowercased() }
        return points.filter { point in
            let who = point.who.lowercased()
            return !who.isEmpty
                && senders.contains { sender in
                    sender == who || sender.split(separator: " ").first.map { String($0) == who } ?? false
                        || who.split(separator: " ").first.map { sender.hasPrefix($0) } ?? false
                }
        }
    }
}

/// Says what a conversation's new messages said: Apple's model where there is one, canned points in UI tests.
public protocol CatchUpReader: Sendable {
    /// At most three points, or `nil` when no model can say: the card then names who wrote.
    func points(for new: CatchUp.NewMessages, in messages: [Message]) async -> [CatchUp.Point]?
}

extension CatchUp {
    /// The new messages the card is about, while it shows.
    public var newMessages: NewMessages? {
        switch self {
        case .hidden: nil
        case .reading(let new), .summarized(let new, _), .counted(let new): new
        }
    }
}
