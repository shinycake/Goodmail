import Foundation
import MailCore
import Testing

@testable import IMAPProvider

/// The index is all that says which thread an expunged UID was in. `changes(since:)` can run again from the same
/// cursor, on a new connection after a drop or in the next sync after one that failed, so it only reads the index:
/// an expunged message's entry stays until its thread is fetched again and found without it.
struct VanishedMessagesTests {
    /// A server with QRESYNC and two folders, the Inbox and `other`.
    private static func login(other: String) -> String {
        #"""
        S: * OK ready
        C: A1 LOGIN "dana@icloud.com" "abcd-efgh-ijkl-mnop"
        S: A1 OK authenticated
        C: A2 CAPABILITY
        S: * CAPABILITY IMAP4rev1 CONDSTORE QRESYNC UIDPLUS ENABLE
        S: A2 OK
        C: A3 ENABLE QRESYNC
        S: A3 OK
        """# + "\n" + list(other: other, tag: 4)
    }

    private static func list(other: String, tag: Int) -> String {
        #"""
        C: A\#(tag) LIST "" "*"
        S: * LIST (\HasNoChildren) "/" "INBOX"
        S: * LIST (\HasNoChildren) "/" "\#(other)"
        S: A\#(tag) OK
        """#
    }

    private static func status(_ folder: String, tag: Int, _ counters: String) -> String {
        """
        C: A\(tag) STATUS "\(folder)" (MESSAGES UIDNEXT UIDVALIDITY HIGHESTMODSEQ)
        S: * STATUS "\(folder)" (\(counters))
        S: A\(tag) OK
        """
    }

    /// Where the last sync left off: two messages in the Inbox, one in the other folder, which gives `label`.
    private static func cursor(other: String, label: String) -> String {
        IMAPCursor(folders: [
            "INBOX": IMAPCursor.Folder(
                IMAPFolderStatus(uidValidity: 7, uidNext: 32, messageCount: 2, highestModSeq: 100),
                label: SystemLabel.inbox, tracking: .modSeq(100)),
            other: IMAPCursor.Folder(
                IMAPFolderStatus(uidValidity: 4, uidNext: 8, messageCount: 1, highestModSeq: 20),
                label: label, tracking: .modSeq(20)),
        ]).rawValue
    }

    private static let otherUnchanged = "MESSAGES 1 UIDNEXT 8 UIDVALIDITY 4 HIGHESTMODSEQ 20"

    /// Since the cursor, message 30 was expunged from the Inbox. Tags run from `tag` to `tag + 2`.
    private static func inboxLostMessage30(tag: Int) -> String {
        [
            status("INBOX", tag: tag, "MESSAGES 1 UIDNEXT 32 UIDVALIDITY 7 HIGHESTMODSEQ 104"),
            IMAPClientTests.select("INBOX", tag: tag + 1, exists: 1),
            "C: A\(tag + 2) UID FETCH 1:* (UID FLAGS) (CHANGEDSINCE 100 VANISHED)",
            "S: * VANISHED (EARLIER) 30",
            "S: A\(tag + 2) OK",
        ].joined(separator: "\n")
    }

    private static let key30 = MessageKey(folder: "INBOX", uidValidity: 7, uid: 30).rawValue
    private static func index() -> MemoryIndex {
        MemoryIndex([MessageIndexEntry(key: key30, threadID: "gone@x", internetMessageID: "gone@x")])
    }

    /// The session runs the whole of `changes(since:)` again on a new connection.
    @Test func aConnectionDroppedPartwayStillNamesTheExpungedMessagesThread() async throws {
        let client = IMAPClientTests.client(
            [Self.login(other: "Sent"), Self.inboxLostMessage30(tag: 5), "-- dropped"].joined(separator: "\n"),
            [
                Self.login(other: "Sent"), Self.inboxLostMessage30(tag: 5),
                Self.status("Sent", tag: 8, Self.otherUnchanged),
            ].joined(separator: "\n"),
            index: Self.index())

        let changes = try await client.changes(since: Self.cursor(other: "Sent", label: SystemLabel.sent))

        #expect(changes.threadIDs == ["gone@x"])
    }

    /// The sync keeps its cursor until the changed threads are fetched and stored, so the next sync asks for the
    /// same changes again.
    @Test func aSyncThatFailsAfterChangesFindsTheSameThreadWhenItRunsAgain() async throws {
        let index = Self.index()
        let changes = [
            Self.login(other: "Sent"), Self.inboxLostMessage30(tag: 5),
            Self.status("Sent", tag: 8, Self.otherUnchanged),
        ].joined(separator: "\n")

        let failing = IMAPClientTests.client(changes + "\n-- dropped", index: index)
        #expect(
            try await failing.changes(since: Self.cursor(other: "Sent", label: SystemLabel.sent)).threadIDs == [
                "gone@x"
            ])
        await #expect(throws: IMAPError.closed) { try await failing.threads(withIDs: ["gone@x"]) }

        let retry = IMAPClientTests.client(
            [
                changes,
                Self.list(other: "Sent", tag: 9),
                IMAPClientTests.select("INBOX", tag: 10, exists: 1),
                "C: A11 UID FETCH 30 (UID FLAGS INTERNALDATE ENVELOPE BODY.PEEK[HEADER.FIELDS (REFERENCES CONTENT-TYPE CONTENT-TRANSFER-ENCODING)] BODY.PEEK[TEXT]<0.2048>)",
                "S: A11 OK",
            ].joined(separator: "\n"),
            index: index)
        let again = try await retry.changes(since: Self.cursor(other: "Sent", label: SystemLabel.sent))
        #expect(again.threadIDs == ["gone@x"])

        let fetch = try await retry.threads(withIDs: again.threadIDs.sorted())
        #expect(fetch.missing == ["gone@x"])
        #expect(index.all.isEmpty, "fetched and found gone, the message leaves the index")
    }

    /// The draft's thread is what the device shows the draft in, so the sync after has to fetch it again.
    @Test func aDeletedDraftsThreadIsNamedByTheNextChanges() async throws {
        let key = MessageKey(folder: "Drafts", uidValidity: 4, uid: 7)
        let client = IMAPClientTests.client(
            [
                Self.login(other: "Drafts"),
                IMAPClientTests.select("Drafts", tag: 5, uidValidity: 4, exists: 1),
                #"C: A6 UID STORE 7 +FLAGS.SILENT (\Deleted)"#, "S: A6 OK",
                "C: A7 UID EXPUNGE 7", "S: * 1 EXPUNGE", "S: A7 OK",
                Self.list(other: "Drafts", tag: 8),
                Self.status("INBOX", tag: 9, "MESSAGES 2 UIDNEXT 32 UIDVALIDITY 7 HIGHESTMODSEQ 100"),
                Self.status("Drafts", tag: 10, "MESSAGES 0 UIDNEXT 8 UIDVALIDITY 4 HIGHESTMODSEQ 21"),
                IMAPClientTests.select("Drafts", tag: 11, uidValidity: 4, exists: 0),
                "C: A12 UID FETCH 1:* (UID FLAGS) (CHANGEDSINCE 20 VANISHED)",
                "S: * VANISHED (EARLIER) 7",
                "S: A12 OK",
            ].joined(separator: "\n"),
            index: MemoryIndex([MessageIndexEntry(key: key.rawValue, threadID: "a0@x", internetMessageID: "d1@x")]))

        try await client.deleteDraft(Message.ID(accountID: IMAPClientTests.account, messageID: key.rawValue))
        let changes = try await client.changes(since: Self.cursor(other: "Drafts", label: SystemLabel.draft))

        #expect(changes.threadIDs == ["a0@x"])
    }
}
