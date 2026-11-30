import Testing

@testable import MailCore

/// Search by meaning widens only plain, short searches, by clean words the search doesn't already hold.
struct RelatedWordsTests {
    @Test(arguments: [
        ("refund for my headphones", "refund for my headphones"),
        ("החזר כספי", "החזר כספי"),
    ])
    func plainWordsAreWidened(typed: String, widened: String) {
        #expect(RelatedWords.widenable(SearchQuery(typed)) == widened)
    }

    @Test(arguments: ["from:dana lunch", "is:unread", "", "one two three four five six seven"])
    func filtersAndLongSearchesAreNot(typed: String) {
        #expect(RelatedWords.widenable(SearchQuery(typed)) == nil)
    }

    @Test func cleanedWordsLeaveOutTheSearchsOwnRepeatsAndOddOnes() {
        let suggested = [
            " Return ", "approved.", "refund", "return", "החזר", "money back", "a whole long phrase here",
            "https://example.com", "", "it's", "go",
        ]
        #expect(
            RelatedWords.cleaned(suggested, besides: "Refund headphones")
                == ["Return", "approved", "החזר", "money back", "it's"])
    }

    @Test func atMostEightWords() {
        let suggested = (1...20).map { "word\($0)" }
        #expect(RelatedWords.cleaned(suggested, besides: "x").count == RelatedWords.most)
    }
}
