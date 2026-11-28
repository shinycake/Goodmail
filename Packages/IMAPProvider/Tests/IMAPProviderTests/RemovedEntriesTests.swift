import Foundation
import MailCore
import Testing

@testable import IMAPProvider

/// The index entry of a message this client expunges or moves away is kept only for a server that will name the
/// UID as gone: with QRESYNC, the next sync reads from the entry which thread that was. Without it nothing ever
/// names the UID, so an entry kept would never be read, and never removed either when its whole thread is gone.
struct RemovedEntriesTests {
    /// Logging in to a server with or without QRESYNC. The commands that follow start at `tag`.
    private static func login(qresync: Bool) -> (transcript: String, tag: Int) {
        let capabilities = qresync ? "IMAP4rev1 CONDSTORE QRESYNC UIDPLUS ENABLE MOVE" : "IMAP4rev1 UIDPLUS MOVE"
        let start = [
            "S: * OK ready",
            #"C: A1 LOGIN "dana@icloud.com" "abcd-efgh-ijkl-mnop""#,
            "S: A1 OK authenticated",
            "C: A2 CAPABILITY",
            "S: * CAPABILITY \(capabilities)",
            "S: A2 OK",
        ]
        let enable = qresync ? ["C: A3 ENABLE QRESYNC", "S: A3 OK"] : []
        let tag = qresync ? 4 : 3
        let list = [
            #"C: A\#(tag) LIST "" "*""#,
            #"S: * LIST (\HasNoChildren) "/" "INBOX""#,
            #"S: * LIST (\HasNoChildren \Trash) "/" "Trash""#,
            #"S: * LIST (\HasNoChildren \Drafts) "/" "Drafts""#,
            #"S: * LIST (\HasNoChildren \Archive) "/" "Archive""#,
            "S: A\(tag) OK",
        ]
        return ((start + enable + list).joined(separator: "\n"), tag + 1)
    }

    /// Selecting `folder` and reading its message at `uid`. Tags `tag` and `tag + 1`.
    private static func read(_ folder: String, uidValidity: UInt32, uid: UInt32, tag: Int) -> String {
        [
            IMAPClientTests.select(folder, tag: tag, uidValidity: uidValidity),
            "C: A\(tag + 1) UID FETCH \(uid) (UID FLAGS INTERNALDATE ENVELOPE BODY.PEEK[HEADER.FIELDS (REFERENCES CONTENT-TYPE CONTENT-TRANSFER-ENCODING)] BODY.PEEK[TEXT]<0.2048>)",
            IMAPClientTests.header(uid: uid, date: "1-Nov-2026 09:00:00 +0000", subject: "a", messageID: "a0@x"),
            "S: A\(tag + 1) OK",
        ].joined(separator: "\n")
    }

    private static func key(_ folder: String, _ uidValidity: UInt32, _ uid: UInt32) -> String {
        MessageKey(folder: folder, uidValidity: uidValidity, uid: uid).rawValue
    }

    /// The whole thread is in Trash. Without QRESYNC no sync will name it again, so nothing else would ever remove
    /// its entry.
    @Test(arguments: [true, false])
    func theEntryOfAMessageDeletedForGoodStaysOnlyForAServerThatWillNameIt(qresync: Bool) async throws {
        let index = MemoryIndex([
            MessageIndexEntry(key: Self.key("Trash", 2, 9), threadID: "a0@x", internetMessageID: "a0@x")
        ])
        let (login, tag) = Self.login(qresync: qresync)
        let client = IMAPClientTests.client(
            [
                login,
                Self.read("Trash", uidValidity: 2, uid: 9, tag: tag),
                #"C: A\#(tag + 2) UID STORE 9 +FLAGS.SILENT (\Deleted)"#, "S: A\(tag + 2) OK",
                "C: A\(tag + 3) UID EXPUNGE 9", "S: * 1 EXPUNGE", "S: A\(tag + 3) OK",
            ].joined(separator: "\n"),
            index: index)

        try await client.perform(.deleteForever, onThread: "a0@x")

        #expect(index.all.map(\.key) == (qresync ? [Self.key("Trash", 2, 9)] : []))
    }

    @Test(arguments: [true, false])
    func theEntryOfAMessageMovedAwayStaysOnlyForAServerThatWillNameIt(qresync: Bool) async throws {
        let index = MemoryIndex([
            MessageIndexEntry(key: Self.key("INBOX", 7, 40), threadID: "a0@x", internetMessageID: "a0@x")
        ])
        let (login, tag) = Self.login(qresync: qresync)
        let client = IMAPClientTests.client(
            [
                login,
                Self.read("INBOX", uidValidity: 7, uid: 40, tag: tag),
                #"C: A\#(tag + 2) UID MOVE 40 "Archive""#, "S: * OK [COPYUID 5 40 1] Moved", "S: A\(tag + 2) OK",
            ].joined(separator: "\n"),
            index: index)

        try await client.perform(.archive, onThread: "a0@x")

        let landed = Self.key("Archive", 5, 1)
        #expect(Set(index.all.map(\.key)) == (qresync ? [landed, Self.key("INBOX", 7, 40)] : [landed]))
    }

    @Test(arguments: [true, false])
    func theEntryOfADeletedDraftStaysOnlyForAServerThatWillNameIt(qresync: Bool) async throws {
        let draft = Self.key("Drafts", 4, 7)
        let index = MemoryIndex([MessageIndexEntry(key: draft, threadID: "d0@x", internetMessageID: "d0@x")])
        let (login, tag) = Self.login(qresync: qresync)
        let client = IMAPClientTests.client(
            [
                login,
                IMAPClientTests.select("Drafts", tag: tag, uidValidity: 4),
                #"C: A\#(tag + 1) UID STORE 7 +FLAGS.SILENT (\Deleted)"#, "S: A\(tag + 1) OK",
                "C: A\(tag + 2) UID EXPUNGE 7", "S: * 1 EXPUNGE", "S: A\(tag + 2) OK",
            ].joined(separator: "\n"),
            index: index)

        try await client.deleteDraft(Message.ID(accountID: IMAPClientTests.account, messageID: draft))

        #expect(index.all.map(\.key) == (qresync ? [draft] : []))
    }
}
