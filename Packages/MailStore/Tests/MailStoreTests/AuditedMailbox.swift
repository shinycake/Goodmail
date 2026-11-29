import Foundation
import GRDB
import MailCore

@testable import MailStore

/// A small mailbox in every state a stream's query branches on, for `StreamTablesTests`: three accounts, one of them
/// outside the Focus and one that mutes on the device; an Inbox longer than a short window, sorted into categories;
/// user labels, cached bodies with files, pins, snoozes asleep and woken, VIPs, a smart mailbox that reads bodies,
/// queued, scheduled and failed mail, and queued actions.
struct AuditedMailbox {
    let database: MailDatabase
    private let url: URL

    static let home = Account(id: AccountID(rawValue: "home"), email: "home@example.com", color: .teal, service: .gmail)
    static let work = Account(
        id: AccountID(rawValue: "work"), email: "work@example.com", color: .orange, service: .imap)
    static let away = Account(id: AccountID(rawValue: "away"), email: "away@example.com", color: .teal, service: .gmail)
    /// Holds the conversations with a body that says "invoice".
    static let invoices = SmartMailbox(
        id: SmartMailbox.ID(rawValue: "invoices"), name: .custom("Invoices"), symbol: "doc",
        filter: .condition(.text(.body, .contains("invoice"))))
    static let dana = Contact(name: "Dana", address: "dana@example.com")
    static let anHourIn = Date(timeIntervalSince1970: 1_800_003_600)

    /// An empty mailbox.
    init() throws {
        try self.init(at: Self.newFile())
    }

    private init(at url: URL) throws {
        self.url = url
        database = try MailDatabase(url: url)
    }

    private static func newFile() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "AuditedMailbox-\(UUID().uuidString)")
            .appending(path: "mail.sqlite")
    }

    /// Filled once. Nothing writes to it after; each test reads a copy.
    private static let template = Result {
        let box = try AuditedMailbox()
        for write in box.filling { try write() }
        return box
    }

    /// A filled mailbox of the test's own: a copy of the one filled once, which spares each test the two dozen
    /// writes that fill one.
    static func filled() throws -> AuditedMailbox {
        let file = newFile()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try template.get().database.writeWithoutTransaction { db in
            try db.execute(sql: "VACUUM INTO ?", arguments: [file.path])
        }
        return try AuditedMailbox(at: file)
    }

    /// A database on the same file, as another process holds it.
    func otherProcess() throws -> MailDatabase { try MailDatabase(url: url) }

    static func id(_ thread: String, in account: Account = home) -> ThreadSummary.ID {
        ThreadSummary.ID(accountID: account.id, threadID: thread)
    }

    /// A thread of `account` named by its place, `h0` the newest of `home`. The accounts interleave by date.
    static func thread(
        _ id: String, in account: Account = home, unread: Bool = false, labels: Set<String> = [SystemLabel.inbox]
    ) -> ThreadSummary {
        let place = Double(id.last?.wholeNumberValue ?? 9)
        let offset: Double = account.id == home.id ? 0 : account.id == work.id ? 60 : 120
        return ThreadSummary(
            id: Self.id(id, in: account), subject: "Subject \(id)", snippet: "Snippet \(id)",
            sender: Contact(name: "Sender \(id)", address: "\(id)@example.com"),
            date: Date(timeIntervalSince1970: 1_800_000_000 - place * 600 - offset), isUnread: unread,
            messageCount: 1, labelIDs: labels)
    }

    /// A message of one of `home`'s threads.
    static func message(_ id: String, in thread: String, body: String, files: [Attachment] = []) -> Message {
        Message(
            id: Message.ID(accountID: home.id, messageID: id), threadID: thread, from: dana, subject: "Subject",
            date: Self.thread(thread).date, labelIDs: [SystemLabel.inbox],
            body: MessageBody(html: "<p>\(body)</p>", plain: body), attachments: files)
    }

    /// A message `home` queued, another one each time.
    static func outgoing(
        inThread thread: String? = nil, purpose: OutgoingMessage.Purpose = .send,
        delivery: OutgoingMessage.Delivery = .queued
    ) -> OutgoingMessage {
        OutgoingMessage(
            draft: Draft(accountID: home.id, to: [dana], subject: "Hello", threadID: thread), purpose: purpose,
            sendAt: anHourIn, delivery: delivery)
    }

    static func intent(_ action: ThreadAction, on thread: String) -> OutboxIntent {
        OutboxIntent(threadID: thread, action: action, createdAt: anHourIn)
    }

    static func sender(_ address: String) throws -> SenderAddress {
        struct NotAnAddress: Error {}
        guard let sender = SenderAddress(address) else { throw NotAnAddress() }
        return sender
    }

    /// The writes that fill an empty mailbox, each kind of row in a write of its own, so a query followed from the
    /// empty database on meets each state as it comes.
    var filling: [() throws -> Void] {
        let (home, work, away) = (Self.home, Self.work, Self.away)
        let files = [
            Attachment(id: "1", filename: "invoice.pdf", mimeType: "application/pdf", size: 10),
            Attachment(
                id: "2", filename: "logo.png", mimeType: "image/png", size: 10, contentID: "logo", isInline: true),
        ]
        return [
            { for account in [home, work, away] { try database.save(account) } },
            { try database.apply(.accounts([home.id, work.id])) },
            {
                try database.apply(
                    StoreChanges(
                        accountID: home.id,
                        labels: [
                            MailLabel(id: SystemLabel.inbox, name: "Inbox", kind: .system),
                            MailLabel(id: "Label_receipts", name: "Receipts", kind: .user),
                        ],
                        signature: "Sent from home", aliases: [Contact(name: nil, address: "alias@example.com")],
                        addressBook: AddressBook(contacts: [Self.dana], fetchedAt: Self.anHourIn),
                        progress: .current(cursor: "1")))
            },
            {
                try database.upsert([
                    Self.thread("h0", unread: true),
                    Self.thread("h1", labels: [SystemLabel.inbox, InboxCategory.social.labelID]),
                    Self.thread("h2", unread: true, labels: [SystemLabel.inbox, InboxCategory.promotions.labelID]),
                    Self.thread("h3"), Self.thread("h4"),
                    Self.thread("h5", labels: [SystemLabel.inbox, "Label_receipts"]),
                    Self.thread("h6", labels: []), Self.thread("h7", labels: [SystemLabel.trash]),
                    Self.thread("h8", unread: true, labels: [SystemLabel.spam]),
                    Self.thread("h9", labels: [SystemLabel.sent, SystemLabel.starred]),
                ])
            },
            {
                try database.upsert([
                    Self.thread("w0", in: work, unread: true), Self.thread("w1", in: work),
                    Self.thread("w2", in: work), Self.thread("a0", in: away, unread: true),
                    Self.thread("a1", in: away),
                ])
            },
            {
                try database.save(
                    [Self.message("m0", in: "h0", body: "The invoice is attached.", files: files)],
                    inThread: Self.id("h0"))
            },
            { try database.save([Self.message("m1", in: "h1", body: "See you there.")], inThread: Self.id("h1")) },
            { try database.record([MessageIndexEntry(key: "m0", threadID: "h0")], account: home.id) },
            { try database.setPins([Self.id("h0"): true, Self.id("h5"): true, Self.id("a1", in: away): true]) },
            {
                try database.setSnoozes([
                    Self.id("h6"): .asleep(until: Date(timeIntervalSince1970: 1_900_000_000), keeper: .thisDevice)
                ])
            },
            { try database.setSnoozes([Self.id("w2", in: work): .woke(at: Self.anHourIn)]) },
            { try database.setVIP(try Self.sender("h1@example.com"), true) },
            { try database.saveSmartMailbox(Self.invoices) },
            { try database.setBadgeSource(.primary, for: home.id) },
            { try database.enqueue(Self.outgoing(inThread: "h0")) },
            { try database.enqueue(Self.outgoing(purpose: .scheduledSend)) },
            { try database.enqueue(Self.outgoing(delivery: .failed(.rejected))) },
            { _ = try database.enqueue([Self.intent(.star(true), on: "h3")], account: home.id) },
            { _ = try database.enqueue([Self.intent(.mute, on: "w1")], account: work.id) },
        ]
    }

    /// The writes that take a filled mailbox apart again, so a query meets each state going too.
    var emptying: [() throws -> Void] {
        [
            { try database.setPins([Self.id("h0"): false, Self.id("h5"): false]) },
            { try database.setSnoozes([Self.id("h6"): nil, Self.id("w2", in: Self.work): nil]) },
            { try database.setVIP(try Self.sender("h1@example.com"), false) },
            { try database.deleteSmartMailbox(Self.invoices.id) },
            { try database.setSmartMailboxes([]) },
            { try database.touchMessages(inThread: Self.id("h0")) },
            { try database.trimCache(to: 0) },
            { try database.apply(StoreChanges(accountID: Self.home.id, deletions: ["h0", "h1", "h2"], labels: [])) },
            { try database.forgetSync(of: Self.home.id) },
            { try database.apply(.everyAccount) },
            { for account in [Self.home, Self.work, Self.away] { try database.removeAccount(account.id) } },
        ]
    }
}
