import Foundation
import GRDB
import MailCore
import Testing

@testable import MailStore

/// A conversation is read for a gist once its messages are stored, and its gist shows in the list until a new message
/// arrives.
struct GistStoreTests {
    private let database: MailDatabase
    private let account = Account(
        id: AccountID(rawValue: "a1"), email: "me@example.com", color: .teal, service: .gmail)
    private let day = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "GistStoreTests-\(UUID().uuidString)")
            .appending(path: "mail.sqlite")
        database = try MailDatabase(url: url)
        try database.save(account)
    }

    private func id(_ threadID: String) -> ThreadSummary.ID {
        ThreadSummary.ID(accountID: account.id, threadID: threadID)
    }

    private func thread(_ threadID: String, at date: Date? = nil, messages: Int = 1, labels: Set<String> = ["INBOX"])
        -> ThreadSummary
    {
        ThreadSummary(
            id: id(threadID), subject: "Deals", snippet: "Hello", sender: Contact(name: nil, address: "a@shop.example"),
            date: date ?? day, isUnread: true, messageCount: messages, labelIDs: labels)
    }

    private func message(_ messageID: String, in threadID: String, at date: Date? = nil) -> Message {
        Message(
            id: Message.ID(accountID: account.id, messageID: messageID), threadID: threadID,
            from: Contact(name: nil, address: "a@shop.example"), subject: "Deals", date: date ?? day,
            body: MessageBody(plain: "Sale ends Friday"))
    }

    private func store(_ summary: ThreadSummary, _ messages: [Message]) throws {
        try database.upsert([summary])
        try database.save(messages, inThread: summary.id)
    }

    private func listedGist(_ threadID: String) throws -> String? {
        try database.read { db in
            try MailDatabase.fetchThreads(db, query: MailDatabase.threadSelection(in: .allMail))
        }
        .first { $0.id == id(threadID) }?.gist
    }

    @Test func onlyWhollyStoredConversationsNotYetReadAreCandidatesNewestFirst() throws {
        try store(thread("old", at: day.addingTimeInterval(-60)), [message("o", in: "old")])
        try store(thread("new"), [message("n", in: "new")])
        try store(thread("partly", messages: 2), [message("p", in: "partly", at: day.addingTimeInterval(-120))])
        try store(thread("unreadable"), [message("u", in: "unreadable")])
        try database.write { db in
            try db.execute(sql: "UPDATE message SET content = '{}' WHERE id = 'u'")
        }
        try store(thread("thrown", labels: [SystemLabel.trash]), [message("x", in: "thrown")])
        try database.upsert([thread("bare")])
        let candidates = try database.gistCandidates(since: day.addingTimeInterval(-3600), limit: 10)
        #expect(candidates.map(\.thread.threadID) == ["new", "old"])
        #expect(candidates.first?.latest.id.messageID == "n")
        #expect(try database.gistCandidates(since: day, limit: 10).map(\.thread.threadID) == ["new"])
    }

    @Test func aLineShowsInTheListUntilANewMessageArrives() throws {
        try store(thread("t"), [message("m", in: "t")])
        try database.recordGists([Gist.Read(thread: id("t"), date: day, outcome: .line("Sale ends Friday"))])
        #expect(try listedGist("t") == "Sale ends Friday")
        #expect(try database.gistCandidates(since: .distantPast, limit: 10).isEmpty)

        let later = day.addingTimeInterval(60)
        try store(thread("t", at: later, messages: 2), [message("m", in: "t"), message("m2", in: "t", at: later)])
        #expect(try listedGist("t") == nil)
        #expect(try database.gistCandidates(since: .distantPast, limit: 10).map(\.latest.id.messageID) == ["m2"])
    }

    @Test func noneIsKeptSoItIsntReadAgainButLaterIsnt() throws {
        try store(thread("none"), [message("a", in: "none")])
        try store(thread("later"), [message("b", in: "later")])
        try database.recordGists([
            Gist.Read(thread: id("none"), date: day, outcome: .none),
            Gist.Read(thread: id("later"), date: day, outcome: .later),
        ])
        #expect(try listedGist("none") == nil)
        #expect(try database.gistCandidates(since: .distantPast, limit: 10).map(\.thread.threadID) == ["later"])
    }

    @Test func aGoneConversationTakesItsGistAndIsntRecorded() throws {
        try store(thread("t"), [message("m", in: "t")])
        try database.recordGists([
            Gist.Read(thread: id("t"), date: day, outcome: .line("Line")),
            Gist.Read(thread: id("gone"), date: day, outcome: .line("Line")),
        ])
        try database.write { db in try db.execute(sql: "DELETE FROM thread WHERE id = 't'") }
        #expect(try database.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM threadGist") } == 0)
    }

    @Test func forgettingThemReadsMailAfresh() throws {
        try store(thread("t"), [message("m", in: "t")])
        try database.recordGists([Gist.Read(thread: id("t"), date: day, outcome: .line("Line"))])
        try database.forgetGists()
        #expect(try listedGist("t") == nil)
        #expect(try database.gistCandidates(since: .distantPast, limit: 10).count == 1)
    }
}
