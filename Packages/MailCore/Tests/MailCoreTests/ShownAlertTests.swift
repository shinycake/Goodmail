import Foundation
import Testing

@testable import MailCore

/// Get Email from Notification finds the alert a Shortcuts Notification automation ran on by its text, and never
/// guesses another email when the text names none it shows.
struct ShownAlertTests {
    private static let account = AccountID(rawValue: "a")
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static func alert(
        _ thread: String, from sender: String, subject: String, preview: String, minutesAgo: Double
    ) -> ShownAlert {
        ShownAlert(
            thread: ThreadSummary.ID(accountID: account, threadID: thread), deliveredAt: now - minutesAgo * 60,
            title: sender, subtitle: subject, body: preview)
    }

    private static let receipt = alert(
        "receipt", from: "Apple", subject: "Your receipt from Apple.", preview: "Total $4.99 Apple ID ...",
        minutesAgo: 1)
    private static let note = alert(
        "note", from: "Dana Levi", subject: "Lunch?", preview: "Are you free on Sunday?", minutesAgo: 0)
    private static let older = alert(
        "older", from: "Apple", subject: "Your receipt from Apple.", preview: "Total $0.99 iCloud+ ...",
        minutesAgo: 30)

    @Test(arguments: [
        "Apple\nYour receipt from Apple.\nTotal $4.99 Apple ID ...",
        "Your receipt from Apple.",
        "TOTAL $4.99 apple id ...",
        "  Apple — Total $4.99 Apple ID ...  ",
    ])
    func theAlertItsTextShowsIsFound(text: String) {
        #expect(ShownAlert.thread(shownAs: text, among: [Self.note, Self.receipt, Self.older]) == Self.receipt.thread)
    }

    @Test func withoutTextTheNewestAlertIsTaken() {
        #expect(ShownAlert.thread(shownAs: nil, among: [Self.receipt, Self.note, Self.older]) == Self.note.thread)
        #expect(ShownAlert.thread(shownAs: " \n", among: [Self.receipt, Self.note]) == Self.note.thread)
    }

    @Test func textNoAlertShowsFindsNothingRatherThanAnotherEmail() {
        #expect(ShownAlert.thread(shownAs: "Your flight is delayed", among: [Self.note, Self.receipt]) == nil)
        #expect(ShownAlert.thread(shownAs: nil, among: []) == nil)
    }

    /// Only the sender's name matching isn't enough: two of their emails show it.
    @Test func theSendersNameAloneFindsNothing() {
        #expect(ShownAlert.thread(shownAs: "Apple", among: [Self.receipt, Self.older]) == nil)
    }

    /// Two alerts that read the same: the newer one is the one that just arrived.
    @Test func ofAlertsThatMatchAlikeTheNewestIsTaken() {
        let again = Self.alert(
            "again", from: "Apple", subject: "Your receipt from Apple.", preview: "Total $4.99 Apple ID ...",
            minutesAgo: 0)
        #expect(ShownAlert.thread(shownAs: "Your receipt from Apple.", among: [Self.receipt, again]) == again.thread)
    }

    /// The alert that shows more of the text wins over one that shows less of it.
    @Test func theAlertThatShowsMoreOfTheTextWins() {
        let text = "Apple\nYour receipt from Apple.\nTotal $0.99 iCloud+ ..."
        #expect(ShownAlert.thread(shownAs: text, among: [Self.receipt, Self.older]) == Self.older.thread)
    }
}
