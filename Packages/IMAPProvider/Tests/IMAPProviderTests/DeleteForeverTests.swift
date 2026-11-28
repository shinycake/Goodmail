import Foundation
import MailCore
import Testing

@testable import IMAPProvider

/// Delete Forever removes the thread from the device at once, and only the copies in Trash from the server. What is
/// left elsewhere comes back with the next sync, which the index has to be able to name the thread for.
struct DeleteForeverTests {
    private static let trashKey = MessageKey(folder: "Trash", uidValidity: 2, uid: 9).rawValue
    private static let inboxKey = MessageKey(folder: "INBOX", uidValidity: 7, uid: 40).rawValue

    /// One message of thread `a0@x` in Trash, and one in the Inbox.
    private static func index() -> MemoryIndex {
        MemoryIndex([
            MessageIndexEntry(key: trashKey, threadID: "a0@x", internetMessageID: "a0@x"),
            MessageIndexEntry(key: inboxKey, threadID: "a0@x", internetMessageID: "a1@x"),
        ])
    }

    /// A QRESYNC server with an Inbox and a Trash.
    private static let login = #"""
        S: * OK ready
        C: A1 LOGIN "dana@icloud.com" "abcd-efgh-ijkl-mnop"
        S: A1 OK authenticated
        C: A2 CAPABILITY
        S: * CAPABILITY IMAP4rev1 CONDSTORE QRESYNC UIDPLUS ENABLE
        S: A2 OK
        C: A3 ENABLE QRESYNC
        S: A3 OK
        """# + "\n" + list(tag: 4)

    private static func list(tag: Int) -> String {
        #"""
        C: A\#(tag) LIST "" "*"
        S: * LIST (\HasNoChildren) "/" "INBOX"
        S: * LIST (\HasNoChildren \Trash) "/" "Trash"
        S: A\#(tag) OK
        """#
    }

    /// Selecting `folder` and reading the message at `uid`, with the server's answer: the message, or nothing when
    /// it is gone. Tags `tag` and `tag + 1`.
    private static func read(_ folder: String, uidValidity: UInt32, uid: UInt32, finding messageID: String?, tag: Int)
        -> String
    {
        let found = messageID.map {
            [IMAPClientTests.header(uid: uid, date: "1-Nov-2026 09:00:00 +0000", subject: "a", messageID: $0)]
        }
        let lines =
            [
                IMAPClientTests.select(folder, tag: tag, uidValidity: uidValidity),
                "C: A\(tag + 1) UID FETCH \(uid) (UID FLAGS INTERNALDATE ENVELOPE BODY.PEEK[HEADER.FIELDS (REFERENCES CONTENT-TYPE CONTENT-TRANSFER-ENCODING)] BODY.PEEK[TEXT]<0.2048>)",
            ] + (found ?? []) + ["S: A\(tag + 1) OK"]
        return lines.joined(separator: "\n")
    }

    private static func status(_ folder: String, tag: Int, _ counters: String) -> String {
        """
        C: A\(tag) STATUS "\(folder)" (MESSAGES UIDNEXT UIDVALIDITY HIGHESTMODSEQ)
        S: * STATUS "\(folder)" (\(counters))
        S: A\(tag) OK
        """
    }

    /// The device drops the whole thread when the action is made. The server still has the Inbox's message, so the
    /// sync after has to name the thread for it to come back: the expunged UID is all the server reports, and the
    /// index is all that says which thread it was in.
    @Test func theNextSyncNamesTheThreadSoWhatIsLeftOfItComesBack() async throws {
        let index = Self.index()
        let cursor = IMAPCursor(folders: [
            "INBOX": IMAPCursor.Folder(
                IMAPFolderStatus(uidValidity: 7, uidNext: 41, messageCount: 1, highestModSeq: 100),
                label: SystemLabel.inbox, tracking: .modSeq(100)),
            "Trash": IMAPCursor.Folder(
                IMAPFolderStatus(uidValidity: 2, uidNext: 10, messageCount: 1, highestModSeq: 20),
                label: SystemLabel.trash, tracking: .modSeq(20)),
        ])
        let client = IMAPClientTests.client(
            [
                Self.login,
                Self.read("Trash", uidValidity: 2, uid: 9, finding: "a0@x", tag: 5),
                Self.read("INBOX", uidValidity: 7, uid: 40, finding: "a1@x", tag: 7),
                IMAPClientTests.select("Trash", tag: 9, uidValidity: 2),
                #"C: A10 UID STORE 9 +FLAGS.SILENT (\Deleted)"#, "S: A10 OK",
                "C: A11 UID EXPUNGE 9", "S: * 1 EXPUNGE", "S: A11 OK",
                // The sync that follows.
                Self.list(tag: 12),
                Self.status("INBOX", tag: 13, "MESSAGES 1 UIDNEXT 41 UIDVALIDITY 7 HIGHESTMODSEQ 100"),
                Self.status("Trash", tag: 14, "MESSAGES 0 UIDNEXT 10 UIDVALIDITY 2 HIGHESTMODSEQ 21"),
                IMAPClientTests.select("Trash", tag: 15, uidValidity: 2, exists: 0),
                "C: A16 UID FETCH 1:* (UID FLAGS) (CHANGEDSINCE 20 VANISHED)",
                "S: * VANISHED (EARLIER) 9",
                "S: A16 OK",
            ].joined(separator: "\n"),
            index: index)

        try await client.perform(.deleteForever, onThread: "a0@x")
        let changes = try await client.changes(since: cursor.rawValue)

        #expect(changes.threadIDs == ["a0@x"])
    }

    /// The connection drops between the server's expunge and its answer, and the session runs the action again on a
    /// new one. Trash no longer holds the message, which is all the second run can see, so it is rejected like any
    /// Delete Forever with nothing to delete. The outbox answers a rejected action by fetching the thread, which
    /// comes back as the server has it.
    @Test func aDeleteWhoseAnswerWasLostIsRejectedWhenRunAgain() async throws {
        let client = IMAPClientTests.client(
            [
                Self.login,
                Self.read("Trash", uidValidity: 2, uid: 9, finding: "a0@x", tag: 5),
                Self.read("INBOX", uidValidity: 7, uid: 40, finding: "a1@x", tag: 7),
                IMAPClientTests.select("Trash", tag: 9, uidValidity: 2),
                #"C: A10 UID STORE 9 +FLAGS.SILENT (\Deleted)"#, "S: A10 OK",
                "C: A11 UID EXPUNGE 9",
                "-- dropped",
            ].joined(separator: "\n"),
            [
                Self.login,
                Self.read("Trash", uidValidity: 2, uid: 9, finding: nil, tag: 5),
                Self.read("INBOX", uidValidity: 7, uid: 40, finding: "a1@x", tag: 7),
            ].joined(separator: "\n"),
            index: Self.index())

        await #expect(throws: ProviderError.rejected) { try await client.perform(.deleteForever, onThread: "a0@x") }
    }
}
