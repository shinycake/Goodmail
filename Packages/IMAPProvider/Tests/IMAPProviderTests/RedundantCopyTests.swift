import Foundation
import MailCore
import Testing

@testable import IMAPProvider

/// A folder never gets a second copy of a message, so a copy that would move where the message already is gets
/// removed instead. The index only says where copies were when the thread was last fetched, and another client may
/// have removed one since, so an action reads every folder the thread is listed in before it changes anything, and
/// goes by what the server showed: removing the source of a move for a copy that is gone would destroy the message.
///
/// The folders are read last name first, and changed first name first.
struct RedundantCopyTests {
    private static let trash = "Deleted Messages"
    private static let work = "&BeIF0QXVBdMF1A-"

    private static func key(_ folder: String, _ uidValidity: UInt32, _ uid: UInt32) -> String {
        MessageKey(folder: folder, uidValidity: uidValidity, uid: uid).rawValue
    }

    /// Fetching the headers of `uid`, and the server's answer: message `messageID`, or nothing when it is gone.
    private static func fetch(
        tag: Int, uid: UInt32, finding messageID: String?, flags: String = #"\Seen"#
    ) -> String {
        let command =
            "C: A\(tag) UID FETCH \(uid) (UID FLAGS INTERNALDATE ENVELOPE BODY.PEEK[HEADER.FIELDS (REFERENCES CONTENT-TYPE CONTENT-TRANSFER-ENCODING)] BODY.PEEK[TEXT]<0.2048>)"
        let found = messageID.map {
            [
                IMAPClientTests.header(
                    uid: uid, flags: flags, date: "1-Nov-2026 09:00:00 +0000", subject: "a", messageID: $0)
            ]
        }
        return ([command] + (found ?? []) + ["S: A\(tag) OK"]).joined(separator: "\n")
    }

    /// The thread's message in the Inbox, and the copy the index lists in `folder`.
    private static func index(copyIn folder: String, _ uidValidity: UInt32, _ uid: UInt32) -> MemoryIndex {
        MemoryIndex([
            MessageIndexEntry(key: key("INBOX", 7, 40), threadID: "a0@x", internetMessageID: "a0@x"),
            MessageIndexEntry(key: key(folder, uidValidity, uid), threadID: "a0@x", internetMessageID: "a0@x"),
        ])
    }

    /// The entries of the lost copy and of the moved one stay until the thread is fetched again, as on any server
    /// with QRESYNC (`RemovedEntriesTests`).
    @Test func aCopyTheIndexListsButTheServerLostDoesntStopTheMove() async throws {
        let index = Self.index(copyIn: Self.trash, 2, 9)
        let client = IMAPClientTests.client(
            [
                IMAPClientTests.login,
                IMAPClientTests.select("INBOX", tag: 5), Self.fetch(tag: 6, uid: 40, finding: "a0@x"),
                IMAPClientTests.select(Self.trash, tag: 7, uidValidity: 2), Self.fetch(tag: 8, uid: 9, finding: nil),
                IMAPClientTests.select("INBOX", tag: 9),
                "C: A10 UID MOVE 40 \"\(Self.trash)\"", "S: * OK [COPYUID 2 40 15] Moved", "S: A10 OK",
            ].joined(separator: "\n"),
            index: index)

        try await client.perform(.trash, onThread: "a0@x")

        #expect(
            Set(index.all.map(\.key)) == [
                Self.key(Self.trash, 2, 15), Self.key(Self.trash, 2, 9), Self.key("INBOX", 7, 40),
            ])
    }

    @Test func aCopyTheServerStillHoldsMakesTheOneMovingThereRedundant() async throws {
        let index = Self.index(copyIn: Self.trash, 2, 9)
        let client = IMAPClientTests.client(
            [
                IMAPClientTests.login,
                IMAPClientTests.select("INBOX", tag: 5), Self.fetch(tag: 6, uid: 40, finding: "a0@x"),
                IMAPClientTests.select(Self.trash, tag: 7, uidValidity: 2),
                Self.fetch(tag: 8, uid: 9, finding: "a0@x"),
                IMAPClientTests.select("INBOX", tag: 9),
                #"C: A10 UID STORE 40 +FLAGS.SILENT (\Deleted)"#, "S: A10 OK",
                "C: A11 UID EXPUNGE 40", "S: A11 OK",
            ].joined(separator: "\n"),
            index: index)

        try await client.perform(.trash, onThread: "a0@x")

        #expect(Set(index.all.map(\.key)) == [Self.key(Self.trash, 2, 9), Self.key("INBOX", 7, 40)])
    }

    /// A folder remade since the index listed the copy has a new UIDVALIDITY, and the old UID names nothing in it.
    @Test func aCopyListedUnderAnOldUIDValidityIsLost() async throws {
        let index = Self.index(copyIn: Self.trash, 1, 9)
        let client = IMAPClientTests.client(
            [
                IMAPClientTests.login,
                IMAPClientTests.select("INBOX", tag: 5), Self.fetch(tag: 6, uid: 40, finding: "a0@x"),
                IMAPClientTests.select(Self.trash, tag: 7, uidValidity: 2),
                IMAPClientTests.select("INBOX", tag: 8),
                "C: A9 UID MOVE 40 \"\(Self.trash)\"", "S: * OK [COPYUID 2 40 15] Moved", "S: A9 OK",
            ].joined(separator: "\n"),
            index: index)

        try await client.perform(.trash, onThread: "a0@x")

        #expect(
            Set(index.all.map(\.key)) == [
                Self.key(Self.trash, 2, 15), Self.key(Self.trash, 1, 9), Self.key("INBOX", 7, 40),
            ])
    }

    @Test func aLabelsCopyTheServerLostIsFiledAgain() async throws {
        let index = Self.index(copyIn: Self.work, 3, 5)
        let client = IMAPClientTests.client(
            [
                IMAPClientTests.login,
                IMAPClientTests.select("INBOX", tag: 5), Self.fetch(tag: 6, uid: 40, finding: "a0@x"),
                IMAPClientTests.select(Self.work, tag: 7, uidValidity: 3), Self.fetch(tag: 8, uid: 5, finding: nil),
                IMAPClientTests.select("INBOX", tag: 9),
                "C: A10 UID COPY 40 \"\(Self.work)\"", "S: A10 OK [COPYUID 3 40 6] Copied",
            ].joined(separator: "\n"),
            index: index)

        try await client.perform(.modifyLabels(add: [Self.work], remove: []), onThread: "a0@x")

        #expect(
            Set(index.all.map(\.key)) == [
                Self.key(Self.work, 3, 6), Self.key(Self.work, 3, 5), Self.key("INBOX", 7, 40),
            ])
    }

    @Test func aLabelsCopyTheServerStillHoldsIsntFiledTwice() async throws {
        let index = Self.index(copyIn: Self.work, 3, 5)
        let client = IMAPClientTests.client(
            [
                IMAPClientTests.login,
                IMAPClientTests.select("INBOX", tag: 5), Self.fetch(tag: 6, uid: 40, finding: "a0@x"),
                IMAPClientTests.select(Self.work, tag: 7, uidValidity: 3),
                Self.fetch(tag: 8, uid: 5, finding: "a0@x"),
            ].joined(separator: "\n"),
            index: index)

        try await client.perform(.modifyLabels(add: [Self.work], remove: []), onThread: "a0@x")

        #expect(index.all.count == 2, "the Work folder already holds the message, so nothing is copied")
    }

    /// The usual archive: older messages of the thread are in Archive already, and the one moving there isn't one of
    /// them.
    @Test func aMessageMovesWhereOnlyTheThreadsOtherMessagesAre() async throws {
        let index = MemoryIndex([
            MessageIndexEntry(key: Self.key("Archive", 5, 1), threadID: "a0@x", internetMessageID: "a0@x"),
            MessageIndexEntry(key: Self.key("INBOX", 7, 40), threadID: "a0@x", internetMessageID: "a1@x"),
        ])
        let client = IMAPClientTests.client(
            [
                IMAPClientTests.login,
                IMAPClientTests.select("INBOX", tag: 5), Self.fetch(tag: 6, uid: 40, finding: "a1@x"),
                IMAPClientTests.select("Archive", tag: 7, uidValidity: 5),
                Self.fetch(tag: 8, uid: 1, finding: "a0@x"),
                IMAPClientTests.select("INBOX", tag: 9),
                #"C: A10 UID MOVE 40 "Archive""#, "S: * OK [COPYUID 5 40 2] Moved", "S: A10 OK",
            ].joined(separator: "\n"),
            index: index)

        try await client.perform(.archive, onThread: "a0@x")

        #expect(
            Set(index.all.map(\.key)) == [
                Self.key("Archive", 5, 1), Self.key("Archive", 5, 2), Self.key("INBOX", 7, 40),
            ])
    }

    /// Two copies of one message both moving to a folder: the first goes there, and the second is then redundant,
    /// since this action filed the first.
    @Test func aCopyThisActionFiledMakesTheNextRedundant() async throws {
        let index = Self.index(copyIn: Self.work, 3, 5)
        let client = IMAPClientTests.client(
            [
                IMAPClientTests.login,
                IMAPClientTests.select("INBOX", tag: 5), Self.fetch(tag: 6, uid: 40, finding: "a0@x"),
                IMAPClientTests.select(Self.work, tag: 7, uidValidity: 3),
                Self.fetch(tag: 8, uid: 5, finding: "a0@x"),
                // The Work folder is still selected.
                #"C: A9 UID MOVE 5 "Deleted Messages""#, "S: * OK [COPYUID 2 5 15] Moved", "S: A9 OK",
                IMAPClientTests.select("INBOX", tag: 10),
                #"C: A11 UID STORE 40 +FLAGS.SILENT (\Deleted)"#, "S: A11 OK",
                "C: A12 UID EXPUNGE 40", "S: A12 OK",
            ].joined(separator: "\n"),
            index: index)

        try await client.perform(.trash, onThread: "a0@x")

        #expect(
            Set(index.all.map(\.key)) == [
                Self.key(Self.trash, 2, 15), Self.key(Self.work, 3, 5), Self.key("INBOX", 7, 40),
            ])
    }

    /// Two versions of a draft, saved one after the other, can share a Message-ID and differ in everything else. The
    /// older one in Trash doesn't make the newer one redundant: removing it would delete the newer text for good. A
    /// draft is one by its flag, or by being in Drafts when the client that saved it set none.
    @Test(arguments: [#"\Seen \Draft"#, #"\Seen"#])
    func aDraftMovesWhereAnOlderVersionOfItIs(flags: String) async throws {
        let index = MemoryIndex([
            MessageIndexEntry(key: Self.key("Drafts", 6, 8), threadID: "d0@x", internetMessageID: "d0@x"),
            MessageIndexEntry(key: Self.key(Self.trash, 2, 9), threadID: "d0@x", internetMessageID: "d0@x"),
        ])
        let client = IMAPClientTests.client(
            [
                IMAPClientTests.login,
                IMAPClientTests.select("Drafts", tag: 5, uidValidity: 6),
                Self.fetch(tag: 6, uid: 8, finding: "d0@x", flags: flags),
                IMAPClientTests.select(Self.trash, tag: 7, uidValidity: 2),
                Self.fetch(tag: 8, uid: 9, finding: "d0@x", flags: flags),
                IMAPClientTests.select("Drafts", tag: 9, uidValidity: 6),
                #"C: A10 UID MOVE 8 "Deleted Messages""#, "S: * OK [COPYUID 2 8 15] Moved", "S: A10 OK",
            ].joined(separator: "\n"),
            index: index)

        try await client.perform(.trash, onThread: "d0@x")

        #expect(index.all.map(\.key).contains(Self.key(Self.trash, 2, 15)))
    }

    /// Nor does a draft in the folder stand for the message that was sent from it.
    @Test func aMessageMovesWhereADraftOfItIs() async throws {
        let index = Self.index(copyIn: Self.trash, 2, 9)
        let client = IMAPClientTests.client(
            [
                IMAPClientTests.login,
                IMAPClientTests.select("INBOX", tag: 5), Self.fetch(tag: 6, uid: 40, finding: "a0@x"),
                IMAPClientTests.select(Self.trash, tag: 7, uidValidity: 2),
                Self.fetch(tag: 8, uid: 9, finding: "a0@x", flags: #"\Seen \Draft"#),
                IMAPClientTests.select("INBOX", tag: 9),
                "C: A10 UID MOVE 40 \"\(Self.trash)\"", "S: * OK [COPYUID 2 40 15] Moved", "S: A10 OK",
            ].joined(separator: "\n"),
            index: index)

        try await client.perform(.trash, onThread: "a0@x")

        #expect(index.all.map(\.key).contains(Self.key(Self.trash, 2, 15)))
    }
}
