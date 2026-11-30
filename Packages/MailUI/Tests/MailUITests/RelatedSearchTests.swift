import Foundation
import MailCore
import Testing

@testable import MailUI

/// Search by meaning adds Apple Intelligence's finds below the word search's, never in place of them.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RelatedSearchTests {
    private let account = Account(id: AccountID(rawValue: "a"), email: "me@example.com", color: .teal, service: .gmail)

    private func thread(_ id: String) -> ThreadSummary {
        ThreadSummary(
            id: ThreadSummary.ID(accountID: account.id, threadID: id), subject: id, snippet: "",
            sender: Contact(name: nil, address: "someone@example.com"),
            date: Date(timeIntervalSince1970: 1_800_000_000),
            isUnread: false, messageCount: 1, labelIDs: [SystemLabel.inbox])
    }

    private struct Widener: QueryWidener {
        let words: [String]
        func words(for query: String) async -> [String] { words }
    }

    private func once(_ threads: [ThreadSummary]) -> AsyncThrowingStream<[ThreadSummary], any Error> {
        AsyncThrowingStream {
            $0.yield(threads)
            $0.finish()
        }
    }

    /// The stream's values until one passes `until`.
    private func next(
        _ iterator: inout AsyncThrowingStream<[ThreadSummary], any Error>.AsyncIterator,
        until done: ([ThreadSummary]) -> Bool
    ) async throws -> [ThreadSummary]? {
        while let threads = try await iterator.next(isolation: #isolation) {
            if done(threads) { return threads }
        }
        return nil
    }

    @Test func aPauseInTypingAsksTheModelAndFollowsItsWords() async throws {
        var asked: [String] = []
        let related = RelatedSearch(
            widener: Widener(words: ["Return", "refund", "החזר"]), isOn: { true },
            local: { words in
                asked = words
                return once([thread("return")])
            }, pause: .zero)
        var results = related.results().makeAsyncIterator()
        related.update(SearchQuery("refund"))
        let found = try await next(&results) { !$0.isEmpty }
        #expect(found?.map(\.id.threadID) == ["return"])
        #expect(asked == ["Return", "החזר"], "the search's own word is left out")
    }

    @Test(arguments: [("from:dana refund", true), ("refund", false)])
    func filtersOrTurnedOffAskNothing(typed: String, isOn: Bool) async throws {
        let related = RelatedSearch(
            widener: Widener(words: ["return"]), isOn: { isOn },
            local: { _ in
                Issue.record("nothing is searched")
                return once([])
            }, pause: .zero)
        var results = related.results().makeAsyncIterator()
        related.update(SearchQuery(typed))
        try await Task.sleep(for: .milliseconds(50))
        #expect(try await results.next(isolation: #isolation) == [])
    }

    @Test func theFindsFollowTheSearchsOwnWithoutRepeatingThem() async {
        let word = thread("word")
        let both = thread("both")
        let meaning = thread("meaning")
        let viewModel = MailboxViewModel(
            mailbox: .allMail, accounts: [account], source: .flat(.whole { once([word, both]) }),
            related: { once([both, meaning]) }, refresh: {})
        await viewModel.observe()

        #expect(viewModel.sections.last?.id == .related)
        #expect(viewModel.sections.last?.threads.map(\.id.threadID) == ["meaning"])
        #expect(viewModel.rows.map(\.threadID) == ["word", "both", "meaning"])
    }

    @Test func nothingNewShowsNoSection() async {
        let word = thread("word")
        let viewModel = MailboxViewModel(
            mailbox: .allMail, accounts: [account], source: .flat(.whole { once([word]) }),
            related: { once([word]) }, refresh: {})
        await viewModel.observe()

        #expect(!viewModel.sections.contains { $0.id == .related })
    }
}
