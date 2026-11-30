import Foundation
import MailCore
import Testing

@testable import MailStore

/// Move's suggestions come from where the stored conversations from the same people are filed.
struct FilingHistoryTests {
    private let database: MailDatabase
    private let account = Account(
        id: AccountID(rawValue: "a1"), email: "tester@example.com", color: .teal, service: .gmail)
    private let own: Set<String> = ["tester@example.com"]

    init() throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "FilingHistoryTests-\(UUID().uuidString)")
            .appending(path: "mail.sqlite")
        database = try MailDatabase(url: url)
        try database.save(account)
        try database.apply(
            StoreChanges(
                accountID: account.id,
                labels: [
                    MailLabel(id: "L1", name: "Receipts", kind: .user),
                    MailLabel(id: "L2", name: "Clients", kind: .user),
                    MailLabel(id: "INBOX", name: "Inbox", kind: .system),
                ]))
    }

    private func id(_ threadID: String) -> ThreadSummary.ID {
        ThreadSummary.ID(accountID: account.id, threadID: threadID)
    }

    private func store(_ threadID: String, from address: String, labels: Set<String>, daysAgo: Double = 1) throws {
        try database.upsert([
            ThreadSummary(
                id: id(threadID), subject: "Subject", snippet: "", sender: Contact(name: nil, address: address),
                date: Date.now.addingTimeInterval(-daysAgo * 86_400), isUnread: false, messageCount: 1,
                labelIDs: labels)
        ])
    }

    @Test func theSendersEarlierFilingIsSuggested() throws {
        try store("old", from: "orders@shop.example", labels: ["L1"], daysAgo: 30)
        try store("new", from: "Orders@Shop.example", labels: ["INBOX"])
        #expect(try database.filingSuggestions(for: [id("new")], offered: ["L1", "L2"], own: own) == ["L1"])
    }

    @Test func aLabelTheThreadHasAndSystemLabelsArentSuggested() throws {
        try store("old", from: "dana@acme.example", labels: ["L2", "INBOX"], daysAgo: 30)
        try store("new", from: "dana@acme.example", labels: ["L2"])
        #expect(try database.filingSuggestions(for: [id("new")], offered: ["L1", "L2", "INBOX"], own: own).isEmpty)
    }

    @Test func colleaguesFilingAddsUp() throws {
        for index in 0..<3 { try store("c\(index)", from: "person\(index)@acme.example", labels: ["L2"], daysAgo: 9) }
        try store("new", from: "someone@acme.example", labels: ["INBOX"])
        #expect(try database.filingSuggestions(for: [id("new")], offered: ["L1", "L2"], own: own) == ["L2"])
    }

    @Test func theReadersOwnAddressAndDomainSayNothing() throws {
        // The reader answered both last; their own filing habits are about the other person, not them.
        for index in 0..<3 { try store("mine\(index)", from: "tester@example.com", labels: ["L1"], daysAgo: 9) }
        try store("colleague", from: "boss@example.com", labels: ["L1"], daysAgo: 9)
        try store("new", from: "Tester@Example.com", labels: ["INBOX"])
        #expect(try database.filingSuggestions(for: [id("new")], offered: ["L1"], own: own).isEmpty)
        try store("dana", from: "dana@example.com", labels: ["INBOX"])
        #expect(try database.filingSuggestions(for: [id("dana")], offered: ["L1"], own: own).isEmpty)
    }

    @Test func filingFromOverAYearAgoIsLeftOut() throws {
        try store("old", from: "orders@shop.example", labels: ["L1"], daysAgo: 400)
        try store("new", from: "orders@shop.example", labels: ["INBOX"])
        #expect(try database.filingSuggestions(for: [id("new")], offered: ["L1"], own: own).isEmpty)
    }

    @Test func threadsFromSeveralAccountsGetNone() throws {
        let other = ThreadSummary.ID(accountID: AccountID(rawValue: "a2"), threadID: "x")
        #expect(try database.filingSuggestions(for: [id("new"), other], offered: ["L1"], own: own).isEmpty)
    }
}
