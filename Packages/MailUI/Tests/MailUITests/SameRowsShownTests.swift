import Foundation
import MailCore
import Testing
import UIKit

@testable import MailUI

/// The list takes the view model's rows only when they changed, since listing 50,000 of them again on every change of
/// the pick took most of a second. What it notes each time the store answers must hold all the same.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SameRowsShownTests {
    private let account = Account(id: AccountID(rawValue: "a"), email: "a@example.com", color: .teal, service: .gmail)

    /// Lets the list's reading of its store go on until `condition` holds.
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<1_000 where !condition() { await Task.yield() }
        #expect(condition())
    }

    @Test func anEmptyCategoryAfterAnEmptyOneStillEndsTheSwitch() async {
        let (answers, answer) = AsyncStream<Void>.makeStream()
        let list = MailboxViewModel(
            accounts: [account],
            source: .categorised(
                InboxCategories(
                    threads: { category, _ in
                        AsyncThrowingStream { feed in
                            guard category == .social else {
                                feed.yield(ThreadListing(whole: []))
                                return
                            }
                            let waiting = Task {
                                for await _ in answers { feed.yield(ThreadListing(whole: [])) }
                            }
                            feed.onTermination = { _ in waiting.cancel() }
                        }
                    },
                    unreadCounts: { AsyncThrowingStream { $0.yield([:]) } }),
                selected: .primary),
            refresh: {})
        let controller = MailboxViewController(viewModel: list)
        controller.loadViewIfNeeded()
        let observing = Task { await list.observe() }
        defer { observing.cancel() }
        await waitUntil { list.listing.hasAnswered }
        controller.updateProperties()

        controller.switchCategory(to: .social)
        controller.updateProperties()
        #expect(controller.recentRemoval == .switching, "Social hasn't answered")

        answer.yield()
        await waitUntil { list.listing.hasAnswered }
        controller.updateProperties()
        #expect(controller.recentRemoval == .none, "Social answered that it is as empty as Primary was")
    }
}
