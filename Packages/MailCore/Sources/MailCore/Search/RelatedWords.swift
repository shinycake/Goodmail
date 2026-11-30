import Foundation

/// Search by meaning: words an email the reader looks for may hold instead of the ones they typed, as "return" and
/// "החזר" for "refund", which Apple's model suggests. The search for them only adds to the word search: its finds
/// show apart, marked as Apple Intelligence's, and never take a word match's place.
public enum RelatedWords {
    /// The most words a search is widened by.
    public static let most = 8

    /// The words of `query` the model may widen: its plain words alone, and only when there are a few. A filter such
    /// as `from:` says exactly what's wanted, and a long query is already specific.
    public static func widenable(_ query: SearchQuery) -> String? {
        guard !query.terms.isEmpty, query.terms.allSatisfy({ $0.name == nil }) else { return nil }
        let text = query.terms.map(\.value).joined(separator: " ")
        let words = text.split(whereSeparator: \.isWhitespace)
        guard (1...6).contains(words.count), text.count <= 80 else { return nil }
        return text
    }

    /// The model's words fit to search: trimmed, each a word or two of letters, numbers, hyphens and apostrophes, of
    /// 3 characters or more (a shorter one, matched as a prefix, would find most mail), without the query's own
    /// words or repeats, and at most `most`.
    public static func cleaned(_ suggested: [String], besides query: String) -> [String] {
        let own = Set(query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init))
        var seen = own
        var words: [String] = []
        for suggestion in suggested {
            let word = suggestion.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            let parts = word.split(whereSeparator: \.isWhitespace)
            guard (1...2).contains(parts.count), (3...30).contains(word.count),
                word.allSatisfy({ $0.isLetter || $0.isNumber || $0.isWhitespace || "-'’".contains($0) }),
                seen.insert(word.lowercased()).inserted
            else { continue }
            words.append(word)
            if words.count == most { break }
        }
        return words
    }
}

/// Suggests words for search by meaning (`RelatedWords`): none when it can't, as for a query in a language Apple's
/// model doesn't read.
public protocol QueryWidener: Sendable {
    func words(for query: String) async -> [String]
}
