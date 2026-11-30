import Foundation

/// Whether a message the reader sent asks for an answer, from the words it adds: a question, or a request to reply,
/// confirm or send something, in English or Hebrew. Plain words, so it works for every language's mail the same way
/// and needs no model; one can settle what it leaves `unclear`.
public enum ReplyExpectation: Equatable, Sendable {
    case expected
    /// A thank-you or a short reply that closes the exchange.
    case notExpected
    case unclear

    /// Reads the message's new words (`ReplyText.text`), without links, whose `?` starts a query, not a question.
    public init(newWords: String) {
        let words = newWords.replacing(/https?:\/\/\S+/, with: "").lowercased()
        if words.contains("?") || Self.asks.contains(where: words.contains) {
            self = .expected
        } else if words.count < 160, Self.closes.contains(where: words.contains) {
            self = .notExpected
        } else {
            self = .unclear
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
}
