import Foundation
import GRDB
import MailCore
import Testing

@testable import MailStore

/// What the Inbox's suggestions keep of each conversation, and what they offer from it.
struct SuggestionStoreTests {
    private let database: MailDatabase
    private let account = Account(
        id: AccountID(rawValue: "a1"), email: "me@example.com", color: .teal, service: .gmail)
    private let day = Date(timeIntervalSince1970: 1_800_000_000)
    /// Two days after `day`, when what came on `day` is old enough to suggest.
    private var later: Date { day.addingTimeInterval(2 * 24 * 3600) }

    init() throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "SuggestionStoreTests-\(UUID().uuidString)")
            .appending(path: "mail.sqlite")
        database = try MailDatabase(url: url)
        try database.save(account)
    }

    private func id(_ threadID: String) -> ThreadSummary.ID {
        ThreadSummary.ID(accountID: account.id, threadID: threadID)
    }

    private func thread(_ threadID: String, at date: Date? = nil, labels: Set<String> = [SystemLabel.inbox])
        -> ThreadSummary
    {
        ThreadSummary(
            id: id(threadID), subject: "News", snippet: "Hello",
            sender: Contact(name: nil, address: "\(threadID)@list.example"), date: date ?? day, isUnread: false,
            messageCount: 1, labelIDs: labels)
    }

    private func message(_ messageID: String, in threadID: String, at date: Date? = nil, list: Bool = true)
        -> Message
    {
        Message(
            id: Message.ID(accountID: account.id, messageID: messageID), threadID: threadID,
            from: Contact(name: nil, address: "\(threadID)@list.example"), subject: "News", date: date ?? day,
            body: MessageBody(plain: "This week's news"),
            unsubscribe: list ? .page(URL(string: "https://list.example/leave")!) : nil)
    }

    private func store(_ threadID: String, at date: Date? = nil, labels: Set<String> = [SystemLabel.inbox]) throws {
        try database.upsert([thread(threadID, at: date, labels: labels)])
        try database.save([message("m-\(threadID)", in: threadID, at: date)], inThread: id(threadID))
    }

    /// Reads every candidate by the rules, as the background pass does.
    private func ruleAll() throws {
        let ruled = try database.triageCandidates(limit: 100).map { Triage.ruled($0, timeZone: .gmt) }
        try database.recordTriage(ruled)
    }

    private func suggestions(at now: Date? = nil) async throws -> [InboxSuggestion] {
        let now = now ?? later
        var values = database.inboxSuggestions(in: .inbox) { now }.makeAsyncIterator()
        return try await values.next(isolation: #isolation) ?? []
    }

    @Test func onlyStoredInboxConversationsNotYetRuledAreCandidates() throws {
        try store("news")
        try store("archived", labels: [])
        try database.upsert([thread("bare")])
        #expect(try database.triageCandidates(limit: 10).map(\.thread.threadID) == ["news"])
        try ruleAll()
        #expect(try database.triageCandidates(limit: 10).isEmpty)
        // A new message leaves the reading behind.
        let newer = day.addingTimeInterval(60)
        try database.upsert([thread("news", at: newer)])
        try database.save([message("m2", in: "news", at: newer)], inThread: id("news"))
        #expect(try database.triageCandidates(limit: 10).map(\.thread.threadID) == ["news"])
    }

    @Test func aConversationTheReaderWroteInIsMarkedSo() throws {
        try store("mine", labels: [SystemLabel.inbox, SystemLabel.sent])
        #expect(try database.triageCandidates(limit: 10).first?.readerWrote == true)
    }

    @Test func threeReadNewslettersAreOfferedUntilPutAside() async throws {
        for name in ["a", "b", "c"] { try store(name) }
        try ruleAll()
        let offered = try await suggestions()
        #expect(offered.map(\.kind) == [.newsletters])
        try database.dismissSuggestions(try #require(offered.first).members, now: later)
        #expect(try await suggestions().isEmpty)
        // A new message in one brings it back.
        let newer = day.addingTimeInterval(60)
        try database.upsert([thread("a", at: newer)])
        try database.save([message("m2", in: "a", at: newer)], inThread: id("a"))
        try ruleAll()
        #expect(try await suggestions().first?.members.map(\.id) == [id("a")], "the others stay put aside")
    }

    @Test func pinnedConversationsStayOut() async throws {
        for name in ["a", "b", "c"] { try store(name) }
        try ruleAll()
        try database.setPins([id("a"): true])
        #expect(try await suggestions().first?.members.map(\.id.threadID).sorted() == ["b", "c"])
    }

    @Test func theModelsReadingsAreKeptAndForgottenApart() async throws {
        for name in ["a", "b", "c"] { try store(name) }
        try ruleAll()
        let pending = try database.pendingTriage(limit: 10)
        #expect(pending.count == 3)
        try database.recordTriageReadings(
            pending.map {
                Triage.Read(thread: $0.thread, date: $0.date, outcome: .answered(.newsletter, .informational))
            }
                + [Triage.Read(thread: id("a"), date: day, outcome: .later)])
        #expect(try database.pendingTriage(limit: 10).isEmpty)
        #expect(try await suggestions().first?.chooser == .appleIntelligence)
        try database.forgetTriageReadings()
        #expect(try database.pendingTriage(limit: 10).count == 3)
        #expect(try await suggestions().first?.chooser == .rules)
        try database.forgetInboxSuggestions()
        #expect(try database.triageCandidates(limit: 10).count == 3)
    }

    @Test func readingsOfConversationsThatLeftTheInboxGo() throws {
        try store("a")
        try ruleAll()
        try database.upsert([thread("a", labels: [])])
        try database.recordTriage([])
        let rows = try database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM threadTriage") }
        #expect(rows == 0)
    }

    @Test func whatWasPutAsideComesBackAfterThirtyDays() async throws {
        for name in ["a", "b", "c"] { try store(name) }
        try ruleAll()
        try database.dismissSuggestions(try await suggestions().flatMap(\.members), now: later)
        #expect(try await suggestions(at: later.addingTimeInterval(29 * 24 * 3600)).isEmpty)
        #expect(try await suggestions(at: later.addingTimeInterval(31 * 24 * 3600)).map(\.kind) == [.newsletters])
    }

    @Test func aVIPsMailStaysOut() async throws {
        for name in ["a", "b", "c", "d"] { try store(name) }
        try ruleAll()
        try database.setVIP(try #require(SenderAddress("a@list.example")), true)
        #expect(try await suggestions().first?.members.count == 3)
        try database.setVIP(try #require(SenderAddress("b@list.example")), true)
        #expect(try await suggestions().first?.members.map(\.id.threadID).sorted() == ["c", "d"])
    }

    @Test func aNewMessageTakesOneConversationOutUntilItIsRead() async throws {
        for name in ["a", "b", "c", "d"] { try store(name) }
        try ruleAll()
        #expect(try await suggestions().first?.members.count == 4)
        let newer = day.addingTimeInterval(60)
        try database.upsert([thread("a", at: newer)])
        try database.save([message("m2", in: "a", at: newer)], inThread: id("a"))
        #expect(try await suggestions().first?.members.count == 3, "a stale reading isn't used")
        try ruleAll()
        #expect(try await suggestions().first?.members.count == 4)
    }

    @Test func whatTheSenderAndSubjectTellIsKept() async throws {
        let invoice = ThreadSummary(
            id: id("vet"), subject: "Vet Care Invoice", snippet: "",
            sender: Contact(name: "Vet Care", address: "billing@vet.example"), date: day, isUnread: false,
            messageCount: 1, labelIDs: [SystemLabel.inbox])
        try database.upsert([invoice])
        try database.save(
            [
                Message(
                    id: Message.ID(accountID: account.id, messageID: "m-vet"), threadID: "vet",
                    from: Contact(name: "Vet Care", address: "billing@vet.example"), subject: "Vet Care Invoice",
                    date: day, body: MessageBody(plain: "Thanks"),
                    unsubscribe: .page(URL(string: "https://vet.example/leave")!))
            ], inThread: id("vet"))
        try ruleAll()
        #expect(try await suggestions().map(\.kind) == [.receipts])
    }
}
