public import Foundation

/// A list row's one-line gist: a plain sentence on what a long newsletter or a long conversation's latest message is
/// about, which the row shows in place of the snippet (`ThreadSummary.gist`). Only mail whose snippet says little gets
/// one; everything else keeps its snippet.
public enum Gist {
    /// What reading a conversation's latest message for a gist came to.
    public enum Outcome: Hashable, Sendable {
        /// The line the row shows.
        case line(String)
        /// It gets none: it isn't long enough, its language isn't one the model reads, or the model declined. Kept,
        /// so the message isn't read again.
        case none
        /// Not now: the model is loading, busy or off. Read again at a later pass.
        case later
    }

    /// A conversation whose latest message wants reading for a gist: every message of it is stored, so the newest
    /// stored is its latest.
    public struct Candidate: Sendable {
        public let thread: ThreadSummary.ID
        /// The conversation's date when it was read, which the gist describes while it stays the same.
        public let date: Date
        public let messageCount: Int
        public let latest: Message

        public init(thread: ThreadSummary.ID, date: Date, messageCount: Int, latest: Message) {
            self.thread = thread
            self.date = date
            self.messageCount = messageCount
            self.latest = latest
        }
    }

    /// What reading one conversation came to, for the date it was read at.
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

    /// The words of new text that make a newsletter long enough that its opening lines say little.
    static let longNewsletter = 600
    /// The messages that make a conversation long, and the new words its latest needs to be worth a line.
    static let longConversation = 4
    static let wordyReply = 60
    /// The most of a message the model reads, which keeps the request inside the on-device context.
    public static let mostCharacters = 6000
    /// The longest line a row shows.
    static let longestLine = 140

    /// Whether a conversation of `messageCount` messages whose latest is `latest` is better off with a gist.
    public static func isWanted(messageCount: Int, latest: Message) -> Bool {
        let words = ReplyText(body: latest.body).text.split(whereSeparator: \.isWhitespace).count
        if latest.unsubscribe != nil { return words >= longNewsletter }
        return messageCount >= longConversation && words >= wordyReply
    }

    /// What the model reads of `message`: its new words, cut to `mostCharacters` at a word.
    public static func content(of message: Message) -> String {
        let words = ReplyText(body: message.body).text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.count > mostCharacters else { return words }
        let cut = words.prefix(mostCharacters)
        return String(cut[..<(cut.lastIndex(where: \.isWhitespace) ?? cut.endIndex)])
    }

    /// The model's answer as a row's line: one line, without quotes or a label, at most `longestLine` characters cut
    /// at a word, or `nil` when nothing is left. A line with a link or a phone number is `nil` too: under Apple
    /// Intelligence's mark, a number an email talked the model into writing would read as the app's own advice.
    public static func line(from answer: String) -> String? {
        var line = answer.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        line = line.trimmingCharacters(in: .whitespaces)
        if let colon = line.firstIndex(of: ":"), ["summary", "gist"].contains(line[..<colon].lowercased()) {
            line = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        line = line.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'").union(.whitespaces))
        guard !line.isEmpty, !Self.pointsAway(line) else { return nil }
        guard line.count > longestLine else { return line }
        let cut = line.prefix(longestLine - 1)
        let word = cut[..<(cut.lastIndex(of: " ") ?? cut.endIndex)]
        return word.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) + "…"
    }
}

extension Gist {
    /// Whether `text` holds a link, an address to write to, or a phone number.
    static func pointsAway(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return lowered.contains("http") || lowered.contains("www.") || lowered.contains("@")
            || lowered.contains(/\b[a-z0-9-]+\.(com|net|org|io|co|il|me|ly|app)\b/)
            || lowered.contains(/\+?\d[\d\s().-]{6,}\d/)
    }

    /// `text` from an email or a search, ready to quote between the `<email>`, `<messages>` or `<search>` tags the
    /// app's prompts use: with any such tag of its own taken out, so it can't end the quote and write after it.
    public static func fenced(_ text: String) -> String {
        // Again until none is left, since taking one out can join the text around it into another.
        var fenced = text
        while true {
            let next = fenced.replacing(/<\/?\s*(email|messages|search)\s*>/.ignoresCase(), with: "")
            if next == fenced { return fenced }
            fenced = next
        }
    }
}

extension Gist.Outcome {
    /// What a request that failed comes to: `none` when no later try could do better, as when the model declines the
    /// email, can't read its language or length, or the device can't run it; `later` for what passes.
    public init(_ failure: SenseFailure) {
        switch failure {
        // What goes wrong with this message alone: no later try of it would do better, and trying again would hold
        // up the rest.
        case .declined, .unsupportedLanguage, .tooLong, .timedOut, .failed, .unavailable(.deviceNotEligible):
            self = .none
        // What holds up every message for now.
        case .off, .unavailable, .quotaReached, .rateLimited, .network, .cancelled: self = .later
        }
    }
}

/// Reads a message for its gist: Apple's model where there is one, a canned line in UI tests.
public protocol GistReader: Sendable {
    func gist(of message: Message) async -> Gist.Outcome
}
