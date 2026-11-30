import Foundation

/// Whether a message the reader sent asks for an answer, from the words it adds: a question, or a request to reply,
/// confirm or send something, in English or Hebrew. Plain words, so it works for every language's mail the same way
/// and needs no model; one can settle what it leaves `unclear`.
public enum ReplyExpectation: Equatable, Sendable {
    case expected
    /// A thank-you or a short reply that closes the exchange.
    case notExpected
    case unclear

    /// Reads the message's new words (`ReplyText.text`), without links, whose `?` starts a query, not a question, and
    /// without the sign-offs that offer help rather than ask for it ("Let me know if you need anything").
    public init(newWords: String) {
        var words = newWords.lowercased()
            .replacing(/(?:https?:\/\/|www\.)\S+/, with: "")
            .replacing(/\S+\.[a-z]{2,}\/\S*/, with: "")
        for signOff in Self.signOffs { words = words.replacing(signOff, with: "") }
        if words.contains("?") || Self.asks.contains(where: { Self.says($0, in: words) }) {
            self = .expected
        } else if words.count < 160, Self.closes.contains(where: { Self.says($0, in: words) }) {
            self = .notExpected
        } else {
            self = .unclear
        }
    }

    /// Whether `words` says `phrase` as words of its own: "can you" isn't in "scan your". A phrase that ends in a
    /// Hebrew prefix letter ("תוכל ל") runs into the next word, and one may follow "ו" or "ש" ("ותעדכן").
    private static func says(_ phrase: String, in words: String) -> Bool {
        let runsOn = phrase.dropLast().last == " "
        return words.ranges(of: phrase).contains { range in
            var start = range.lowerBound
            if start > words.startIndex, "וש".contains(words[words.index(before: start)]) {
                start = words.index(before: start)
            }
            let startsWord = start == words.startIndex || !words[words.index(before: start)].isLetter
            let endsWord = runsOn || range.upperBound == words.endIndex || !words[range.upperBound].isLetter
            let negated = words[..<range.lowerBound].hasSuffix("אי ")
            return startsWord && endsWord && !negated
        }
    }

    /// Phrases that ask the reader's correspondent to answer or act.
    private static let asks = [
        "let me know", "can you", "could you", "would you", "will you", "please confirm", "please send",
        "please reply", "please advise", "please share", "get back to me", "looking forward to hearing",
        "any update", "waiting for your", "awaiting your",
        "תודיע", "תעדכן", "אשמח לתשובה", "אשמח לשמוע", "מה דעתך", "תוכל ל", "תוכלי ל", "אפשר ל", "מחכה לתשובה",
        "תחזור אליי", "תחזרי אליי", "נא לאשר",
    ]

    /// Phrases that close an exchange.
    private static let closes = ["thanks", "thank you", "got it", "sounds good", "תודה", "מעולה", "סגור"]

    /// Offers of more help that end a message without asking anything.
    private static let signOffs = [
        "let me know if you need", "let me know if you have any questions", "let me know if there's anything",
        "let me know if anything", "אם תצטרך משהו", "אם תצטרכי משהו", "אם צריך משהו",
    ]
}
