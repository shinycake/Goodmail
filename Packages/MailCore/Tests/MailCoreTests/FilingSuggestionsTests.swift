import Testing

@testable import MailCore

/// Move suggests the labels the reader's own filing of the same people shows a habit for.
struct FilingSuggestionsTests {
    let offered = ["Receipts", "Travel", "Clients", "Family"]

    func filed(_ address: String, _ label: String, times: Int = 1) -> [FilingSuggestions.Filed] {
        Array(repeating: FilingSuggestions.Filed(senderAddress: address, labelID: label), count: times)
    }

    @Test func oneConversationFromTheSameAddressIsEnough() {
        let suggestions = FilingSuggestions.suggest(
            from: filed("Orders@Shop.example", "Receipts"), senders: ["orders@shop.example"], offered: offered,
            excluded: [])
        #expect(suggestions == ["Receipts"])
    }

    @Test func colleaguesAtTheSameDomainCountOnceTheyAddUp() {
        let twice = filed("a@acme.example", "Clients", times: 2)
        let thrice = filed("a@acme.example", "Clients", times: 3)
        #expect(
            FilingSuggestions.suggest(from: twice, senders: ["b@acme.example"], offered: offered, excluded: []).isEmpty)
        #expect(
            FilingSuggestions.suggest(from: thrice, senders: ["b@acme.example"], offered: offered, excluded: [])
                == ["Clients"])
    }

    @Test func aPublicDomainSharesNothing() {
        let suggestions = FilingSuggestions.suggest(
            from: filed("stranger@gmail.com", "Family", times: 5), senders: ["dana@gmail.com"], offered: offered,
            excluded: [])
        #expect(suggestions.isEmpty)
    }

    @Test func theStrongestHabitComesFirstAndTiesKeepTheListsOrder() {
        let history =
            filed("dana@acme.example", "Travel") + filed("dana@acme.example", "Clients", times: 2)
            + filed("dana@acme.example", "Receipts")
        let suggestions = FilingSuggestions.suggest(
            from: history, senders: ["dana@acme.example"], offered: offered, excluded: [])
        #expect(suggestions == ["Clients", "Receipts"])
    }

    @Test func labelsTheMailHasOrMoveDoesntOfferAreLeftOut() {
        let history = filed("dana@acme.example", "Clients", times: 3) + filed("dana@acme.example", "Hidden", times: 9)
        let suggestions = FilingSuggestions.suggest(
            from: history, senders: ["dana@acme.example"], offered: offered, excluded: ["Clients"])
        #expect(suggestions.isEmpty)
    }

    @Test(
        arguments: [
            ("dana@Acme.Example", "acme.example"), ("dana@gmail.com", nil), ("no-at-sign", nil), ("dana@", nil),
        ] as [(String, String?)])
    func sharedDomains(address: String, domain: String?) {
        #expect(FilingSuggestions.sharedDomain(of: address) == domain)
    }
}
