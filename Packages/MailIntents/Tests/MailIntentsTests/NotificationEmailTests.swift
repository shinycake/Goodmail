import Foundation
import MailCore
import Testing

@testable import MailIntents

/// Get Email from Notification hands an automation the whole email of the alert it ran on.
struct NotificationEmailTests {
    private let account = Account(
        id: AccountID(rawValue: "A1"), email: "me@example.com", color: .teal, service: .gmail)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let shop = Contact(name: "Shop", address: "orders@shop.com")

    private func thread(_ id: String, subject: String) -> ThreadSummary {
        ThreadSummary(
            id: ThreadSummary.ID(accountID: account.id, threadID: id), subject: subject, snippet: "", sender: shop,
            date: now, isUnread: true, messageCount: 1, labelIDs: [SystemLabel.inbox])
    }

    private func message(_ id: String, in thread: ThreadSummary, body: String) -> Message {
        Message(
            id: Message.ID(accountID: account.id, messageID: id), threadID: thread.id.threadID, from: shop,
            to: [Contact(name: nil, address: account.email)], subject: thread.subject, date: now,
            labelIDs: [SystemLabel.inbox], body: MessageBody(plain: body))
    }

    private func alert(for thread: ThreadSummary, minutesAgo: Double) -> ShownAlert {
        ShownAlert(
            thread: thread.id, deliveredAt: now - minutesAgo * 60, title: "Shop", subtitle: thread.subject,
            body: "Thanks for your order")
    }

    @Test func theAlertsWholeEmailIsFetchedWhenTheDeviceLacksIt() async throws {
        let order = thread("order", subject: "Order #1182 confirmed")
        let other = thread("other", subject: "Your weekly picks")
        let host = FakeHost(
            accountList: [account], stored: [order, other],
            onServer: [order.id: [message("m1", in: order, body: "Merchant: Shop\nTotal: $65.08")]])
        let email = try await Catalog(host: host, now: now).email(
            shownAs: "Shop\nOrder #1182 confirmed\nThanks for your order",
            among: [alert(for: other, minutesAgo: 0), alert(for: order, minutesAgo: 1)])
        #expect(email.id == "A1/order/m1")
        #expect(email.body == "Merchant: Shop\nTotal: $65.08")
        #expect(email.totalAmount == 65.08)
    }

    @Test func aNotificationNoAlertShowsFails() async throws {
        let order = thread("order", subject: "Order #1182 confirmed")
        let host = FakeHost(accountList: [account], stored: [order])
        await #expect(throws: IntentError.self) {
            try await Catalog(host: host, now: now).email(
                shownAs: "Your flight is delayed", among: [alert(for: order, minutesAgo: 0)])
        }
    }
}
