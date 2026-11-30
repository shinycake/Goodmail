public import Foundation

/// A time a message's words name, as Apple's data detectors read it, with the words around it, which say what
/// happens then: a calendar chip is offered only for one that is the reader's event (`MentionedEvents`).
public struct MentionedTime: Hashable, Sendable {
    public let start: Date
    public let end: Date?
    public let isAllDay: Bool
    /// The words around the time on its line, at most `MentionedTime.around` characters each side.
    public let excerpt: String
    /// The sentence the time is in, which says what happens then without the neighbouring sentences' words.
    public let sentence: String

    /// Words whose dot doesn't end a sentence. A single letter's doesn't either ("a.m.", "J. Smith").
    private static let abbreviations: Set<String> = [
        "dr", "mr", "mrs", "ms", "st", "jr", "sr", "vs", "prof", "no", "etc", "approx", "dept", "ave", "rd",
    ]

    /// How much of the line on each side of a time its excerpt keeps.
    public static let around = 100

    /// `sentence` is `excerpt` when not given.
    public init(start: Date, end: Date? = nil, isAllDay: Bool = false, excerpt: String, sentence: String? = nil) {
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.excerpt = excerpt
        self.sentence = sentence ?? excerpt
    }

    /// The words around `range` in `text`: its line, cut to `around` characters each side.
    static func excerpt(of text: String, around range: Range<String.Index>) -> String {
        let line = text.lineRange(for: range)
        let start = text.index(range.lowerBound, offsetBy: -around, limitedBy: line.lowerBound) ?? line.lowerBound
        let end = text.index(range.upperBound, offsetBy: around, limitedBy: line.upperBound) ?? line.upperBound
        return text[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The sentence holding `range` in `text`, within its line. A sentence ends at ".", "!" or "?" before a space,
    /// but not at an abbreviation's dot ("Dr. Patel", "10 a.m. sharp"), which would cut its words in two.
    static func sentence(of text: String, around range: Range<String.Index>) -> String {
        let line = text.lineRange(for: range)
        func endsSentence(at index: String.Index) -> Bool {
            guard "!?.".contains(text[index]) else { return false }
            let next = text.index(after: index)
            guard next == line.upperBound || text[next].isWhitespace else { return false }
            guard text[index] == "." else { return true }
            let word = String(text[line.lowerBound..<index].reversed().prefix { $0.isLetter }.reversed())
            return word.count > 1 && !abbreviations.contains(word.lowercased())
        }
        var start = range.lowerBound
        while start > line.lowerBound {
            let previous = text.index(before: start)
            if endsSentence(at: previous) { break }
            start = previous
        }
        var end = range.upperBound
        while end < line.upperBound {
            let isEnd = endsSentence(at: end)
            end = text.index(after: end)
            if isEnd { break }
        }
        return text[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
