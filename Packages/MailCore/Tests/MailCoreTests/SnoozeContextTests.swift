import Foundation
import MailCore
import Testing

/// Smart snooze reads a conversation's latest message, in its own words only.
struct SnoozeContextTests {
    private let account = AccountID(rawValue: "account")
    private let thread = ThreadSummary.ID(accountID: AccountID(rawValue: "account"), threadID: "t")

    private func message(_ id: String, at seconds: TimeInterval, from name: String?, plain: String) -> Message {
        Message(
            id: Message.ID(accountID: account, messageID: id), threadID: "t",
            from: Contact(name: name, address: "dana@example.com"), subject: "Trip",
            date: Date(timeIntervalSince1970: seconds),
            body: MessageBody(plain: plain))
    }

    @Test func itReadsTheLatestMessageWithoutTheHistoryItQuotes() throws {
        let messages = [
            message(
                "new", at: 2000, from: "Dana", plain: "Boarding is at 7.\n\nOn Monday, Sam wrote:\n> When do we fly?"),
            message("old", at: 1000, from: "Sam", plain: "When do we fly?"),
        ]
        let email = try #require(SnoozeContext(thread: thread, messages: messages))
        #expect(
            email.key == SnoozeContext.Key(thread: thread, message: Message.ID(accountID: account, messageID: "new")))
        #expect(email.text == "Boarding is at 7.")
        #expect(email.sender == "Dana")
        #expect(email.sent == Date(timeIntervalSince1970: 2000))
    }

    @Test func aSenderWithoutANameIsTheirAddress() throws {
        let email = try #require(
            SnoozeContext(thread: thread, messages: [message("m", at: 1, from: nil, plain: "Hi")]))
        #expect(email.sender == "dana@example.com")
    }

    @Test func aLongMessageIsCut() throws {
        let long = String(repeating: "word ", count: 3000)
        let email = try #require(
            SnoozeContext(thread: thread, messages: [message("m", at: 1, from: "Dana", plain: long)]))
        #expect(email.text.count == SnoozeContext.longest)
    }

    @Test func aConversationWithoutMessagesHasNothingToRead() {
        #expect(SnoozeContext(thread: thread, messages: []) == nil)
    }
}
