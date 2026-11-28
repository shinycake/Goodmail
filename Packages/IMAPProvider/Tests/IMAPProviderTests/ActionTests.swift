import Foundation
import MailCore
import Testing

@testable import IMAPProvider

struct CopyPlanTests {
    private func plan(_ action: ThreadAction, in folder: String?, flags: Set<String> = [#"\Seen"#]) -> CopyPlan {
        CopyPlan(action: action, folderLabel: folder, flags: flags)
    }

    @Test func starAndReadAreFlags() {
        #expect(plan(.star(true), in: "INBOX") == CopyPlan(addFlags: [#"\Flagged"#]))
        #expect(
            plan(.star(false), in: "INBOX", flags: [#"\Seen"#, #"\Flagged"#]) == CopyPlan(removeFlags: [#"\Flagged"#]))
        #expect(plan(.markRead(true), in: "INBOX", flags: []) == CopyPlan(addFlags: [#"\Seen"#]))
        #expect(plan(.markRead(false), in: "INBOX") == CopyPlan(removeFlags: [#"\Seen"#]))
        #expect(plan(.markRead(true), in: "INBOX") == CopyPlan(), "replaying changes nothing")
    }

    @Test func foldersBecomeMoves() {
        #expect(plan(.archive, in: "INBOX").placement == .move(toLabel: nil))
        #expect(plan(.archive, in: nil).placement == .stay)
        #expect(plan(.trash, in: "INBOX").placement == .move(toLabel: "TRASH"))
        #expect(plan(.untrash, in: "TRASH").placement == .move(toLabel: nil))
        #expect(plan(.reportSpam, in: "INBOX").placement == .move(toLabel: "SPAM"))
        #expect(plan(.moveToInbox, in: "SPAM").placement == .move(toLabel: "INBOX"))
        #expect(plan(.move(to: .label("Work"), from: .inbox), in: "INBOX").placement == .move(toLabel: "Work"))
        #expect(plan(.move(to: .inbox, from: .trash), in: "TRASH").placement == .move(toLabel: "INBOX"))
    }

    @Test func addingALabelFilesACopy() {
        let label = plan(.modifyLabels(add: ["Work"], remove: []), in: "INBOX")
        #expect(label == CopyPlan(copies: ["Work"]))
        #expect(plan(.modifyLabels(add: [], remove: ["Work"]), in: "Work").placement == .move(toLabel: nil))
    }

    @Test func sentMailOnlyMovesToTrash() {
        #expect(plan(.archive, in: "SENT") == CopyPlan())
        #expect(plan(.reportSpam, in: "SENT") == CopyPlan())
        #expect(plan(.move(to: .label("Work"), from: .inbox), in: "SENT") == CopyPlan())
        #expect(plan(.trash, in: "SENT").placement == .move(toLabel: "TRASH"))
        #expect(plan(.trash, in: "DRAFT").placement == .move(toLabel: "TRASH"))
    }

    @Test func deleteForeverExpungesOnlyTheCopyInTrash() {
        #expect(plan(.deleteForever, in: "TRASH") == CopyPlan(placement: .expunge))
        #expect(plan(.deleteForever, in: "INBOX") == CopyPlan())
        #expect(plan(.deleteForever, in: "SENT") == CopyPlan())
    }
}

struct ICloudActionTests {
    @Test func archivingMovesTheInboxCopiesAndIndexesThemWhereTheyLand() async throws {
        let inbox = { (uid: UInt32) in MessageKey(folder: "INBOX", uidValidity: 7, uid: uid).rawValue }
        let sent = MessageKey(folder: "Sent Messages", uidValidity: 9, uid: 3).rawValue
        let index = MemoryIndex([
            MessageIndexEntry(key: inbox(40), threadID: "a0@x", internetMessageID: "a0@x"),
            MessageIndexEntry(key: inbox(41), threadID: "a0@x", internetMessageID: "a2@x"),
            MessageIndexEntry(key: sent, threadID: "a0@x", internetMessageID: "s1@x"),
        ])
        let client = IMAPClientTests.client(
            [
                IMAPClientTests.login,
                IMAPClientTests.select("Sent Messages", tag: 5, uidValidity: 9),
                "C: A6 UID FETCH 3 (UID FLAGS INTERNALDATE ENVELOPE BODY.PEEK[HEADER.FIELDS (REFERENCES CONTENT-TYPE CONTENT-TRANSFER-ENCODING)] BODY.PEEK[TEXT]<0.2048>)",
                IMAPClientTests.header(uid: 3, date: "1-Nov-2026 12:00:00 +0000", subject: "s", messageID: "s1@x"),
                "S: A6 OK",
                IMAPClientTests.select("INBOX", tag: 7),
                "C: A8 UID FETCH 40:41 (UID FLAGS INTERNALDATE ENVELOPE BODY.PEEK[HEADER.FIELDS (REFERENCES CONTENT-TYPE CONTENT-TRANSFER-ENCODING)] BODY.PEEK[TEXT]<0.2048>)",
                IMAPClientTests.header(uid: 40, date: "1-Nov-2026 09:00:00 +0000", subject: "a", messageID: "a0@x"),
                IMAPClientTests.header(
                    uid: 41, flags: "", date: "2-Nov-2026 09:00:00 +0000", subject: "b", messageID: "a2@x"),
                "S: A8 OK",
                // The Inbox is still selected, and nothing changes in Sent.
                "C: A9 UID STORE 41 +FLAGS.SILENT (\\Seen)",
                "S: A9 OK",
                "C: A10 UID MOVE 40:41 \"Archive\"",
                "S: * OK [COPYUID 5 40:41 100:101] Moved",
                "S: * 1 EXPUNGE",
                "S: * 1 EXPUNGE",
                "S: A10 OK Move completed",
            ].joined(separator: "\n"),
            index: index)

        try await client.perform(.modifyLabels(add: [], remove: ["INBOX", "UNREAD"]), onThread: "a0@x")

        // On this QRESYNC server the entries of the Inbox's UIDs stay until the thread is fetched again
        // (`RemovedEntriesTests`).
        #expect(
            index.all.map(\.key) == [
                MessageKey(folder: "Archive", uidValidity: 5, uid: 100).rawValue,
                MessageKey(folder: "Archive", uidValidity: 5, uid: 101).rawValue,
                inbox(40), inbox(41), sent,
            ])
        #expect(index.all.map(\.internetMessageID) == ["a0@x", "a2@x", "a0@x", "a2@x", "s1@x"])
    }

    /// The UIDs an action changes are the ones it read. A folder remade in between has given them to other
    /// messages, or to none.
    @Test func aFolderRemadeWhileTheActionRunsIsLeftAsItIs() async throws {
        let index = MemoryIndex([
            MessageIndexEntry(
                key: MessageKey(folder: "INBOX", uidValidity: 7, uid: 40).rawValue, threadID: "a0@x",
                internetMessageID: "a0@x"),
            MessageIndexEntry(
                key: MessageKey(folder: "Sent Messages", uidValidity: 9, uid: 3).rawValue, threadID: "a0@x",
                internetMessageID: "s1@x"),
        ])
        let fetch = { (tag: Int, uid: UInt32, messageID: String) in
            [
                "C: A\(tag) UID FETCH \(uid) (UID FLAGS INTERNALDATE ENVELOPE BODY.PEEK[HEADER.FIELDS (REFERENCES CONTENT-TYPE CONTENT-TRANSFER-ENCODING)] BODY.PEEK[TEXT]<0.2048>)",
                IMAPClientTests.header(uid: uid, date: "1-Nov-2026 09:00:00 +0000", subject: "a", messageID: messageID),
                "S: A\(tag) OK",
            ].joined(separator: "\n")
        }
        let client = IMAPClientTests.client(
            [
                IMAPClientTests.login,
                IMAPClientTests.select("Sent Messages", tag: 5, uidValidity: 9), fetch(6, 3, "s1@x"),
                IMAPClientTests.select("INBOX", tag: 7), fetch(8, 40, "a0@x"),
                #"C: A9 UID MOVE 40 "Deleted Messages""#, "S: * OK [COPYUID 2 40 15] Moved", "S: A9 OK",
                IMAPClientTests.select("Sent Messages", tag: 10, uidValidity: 10),
            ].joined(separator: "\n"),
            index: index)

        await #expect(throws: ProviderError.rejected) { try await client.perform(.trash, onThread: "a0@x") }
    }

    @Test func aThreadTheIndexDoesntKnowIsNotFound() async throws {
        let client = IMAPClientTests.client(IMAPClientTests.login, index: MemoryIndex())
        await #expect(throws: ProviderError.notFound) { try await client.perform(.trash, onThread: "gone@x") }
    }
}
