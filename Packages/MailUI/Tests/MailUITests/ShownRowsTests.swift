import Foundation
import MailCore
import Testing
import UIKit

@testable import MailUI

/// What a mailbox list has to change as it takes the view model's sections.
@MainActor
struct ShownRowsTests {
    private func thread(_ name: String, unread: Bool = false) -> ThreadSummary {
        ThreadSummary(
            id: ThreadSummary.ID(accountID: AccountID(rawValue: "a"), threadID: name), subject: "s", snippet: "",
            sender: Contact(name: nil, address: "x@example.com"), date: Date(timeIntervalSince1970: 0),
            isUnread: unread, messageCount: 1, labelIDs: ["INBOX"])
    }

    private func sections(_ titles: [(MailboxSection, String)]) -> [MailboxViewModel.Section] {
        titles.map { MailboxViewModel.Section(id: $0.0, title: $0.1, threads: []) }
    }

    private func rows(_ sections: [MailboxViewModel.Section]) throws -> ShownRows {
        try change(ShownRows(), to: sections).rows
    }

    private func change(_ shown: ShownRows, to sections: [MailboxViewModel.Section]) throws -> ShownRows.Change {
        guard case .changed(let change) = shown.taking(sections) else {
            throw Unchanged()
        }
        return change
    }

    private struct Unchanged: Error {}

    private func isSame(_ shown: ShownRows, as sections: [MailboxViewModel.Section]) -> Bool {
        if case .same = shown.taking(sections) { true } else { false }
    }

    /// Trashing every row of a section takes the section away. The sections left keep their titles, so none of their
    /// rows are reloaded under the list's own animation.
    @Test func aSectionLeavingRetitlesNothing() throws {
        let shown = try rows(sections([(.time(.thisEvening), "This Evening"), (.time(.yesterday), "Yesterday")]))

        let change = try change(shown, to: sections([(.time(.yesterday), "Yesterday")]))

        #expect(change.retitled.isEmpty)
        #expect(change.rows.title(of: .time(.yesterday)) == "Yesterday")
        #expect(change.rows.title(of: .time(.thisEvening)) == nil)
    }

    @Test func aSectionArrivingRetitlesNothing() throws {
        let shown = try rows(sections([(.time(.yesterday), "Yesterday")]))

        let change = try change(shown, to: sections([(.pinned, "Pinned"), (.time(.yesterday), "Yesterday")]))

        #expect(change.retitled.isEmpty)
        #expect(change.rows.title(of: .pinned) == "Pinned")
    }

    @Test func onlyASectionWhoseTitleChangedIsRetitled() throws {
        let shown = try rows(sections([(.time(.thisWeek), "This Week"), (.time(.lastWeek), "Last Week")]))

        let change = try change(
            shown, to: sections([(.time(.thisWeek), "Cette semaine"), (.time(.lastWeek), "Last Week")]))

        #expect(change.retitled == [.time(.thisWeek)])
        #expect(change.rows.title(of: .time(.thisWeek)) == "Cette semaine")
    }

    @Test func theSameRowsAgainChangeNothing() throws {
        let listed = [
            MailboxViewModel.Section(id: .time(.yesterday), title: "Yesterday", threads: [thread("1"), thread("2")])
        ]
        let shown = try rows(listed)
        #expect(isSame(shown, as: listed))
        // Regrouped into arrays of their own, as each answer from the store does.
        let regrouped = [
            MailboxViewModel.Section(id: .time(.yesterday), title: "Yesterday", threads: [thread("1"), thread("2")])
        ]
        #expect(isSame(shown, as: regrouped))
    }

    @Test func rowsThatLeftAreToldApartFromRowsThatChanged() throws {
        let shown = try rows([
            MailboxViewModel.Section(
                id: .time(.yesterday), title: "Yesterday", threads: [thread("1"), thread("2"), thread("3")])
        ])

        let change = try change(
            shown,
            to: [
                MailboxViewModel.Section(
                    id: .time(.yesterday), title: "Yesterday", threads: [thread("1", unread: true), thread("3")])
            ])

        #expect(change.left.map(\.id.threadID) == ["2"])
        #expect(change.snapshot.itemIdentifiers.map(\.threadID) == ["1", "3"])
        #expect(change.snapshot.reconfiguredItemIdentifiers.map(\.threadID) == ["1"], "the one now unread")
        #expect(change.rows[thread("1").id]?.isUnread == true)
        #expect(change.rows[thread("2").id] == nil)
    }
}
