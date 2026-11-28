import Foundation
import MailCore
import Testing

@testable import IMAPProvider

/// An action that files mail in a role folder the account lacks makes the folder, or is refused: it never leaves the
/// mail where it was and reports success.
struct MissingRoleFolderTests {
    /// Logging in to a server that lists `folders` with `delimiter`, marking those in `roles` with their special-use
    /// attribute.
    private static func login(
        listing folders: [String], delimiter: String = "/", roles: [String: String] = [:]
    ) -> String {
        """
        S: * OK ready
        C: A1 LOGIN "dana@icloud.com" "abcd-efgh-ijkl-mnop"
        S: A1 OK authenticated
        C: A2 CAPABILITY
        S: * CAPABILITY IMAP4rev1 UIDPLUS MOVE
        S: A2 OK
        \(list(folders, tag: 3, delimiter: delimiter, roles: roles))
        """
    }

    private static func list(
        _ folders: [String], tag: Int, delimiter: String = "/", roles: [String: String] = [:]
    ) -> String {
        let lines = folders.map { name in
            #"S: * LIST (\HasNoChildren\#(roles[name].map { " " + $0 } ?? "")) "\#(delimiter)" "\#(name)""#
        }
        return (["C: A\(tag) LIST \"\" \"*\""] + lines + ["S: A\(tag) OK"]).joined(separator: "\n")
    }

    /// A message of thread `a0@x` in the Inbox, unread, and the commands that read it for an action.
    private static let inboxKey = MessageKey(folder: "INBOX", uidValidity: 7, uid: 40).rawValue
    private static func index() -> MemoryIndex {
        MemoryIndex([MessageIndexEntry(key: inboxKey, threadID: "a0@x", internetMessageID: "a0@x")])
    }
    private static func readInbox(tag: Int) -> String {
        [
            IMAPClientTests.select("INBOX", tag: tag),
            "C: A\(tag + 1) UID FETCH 40 (UID FLAGS INTERNALDATE ENVELOPE BODY.PEEK[HEADER.FIELDS (REFERENCES CONTENT-TYPE CONTENT-TRANSFER-ENCODING)] BODY.PEEK[TEXT]<0.2048>)",
            IMAPClientTests.header(
                uid: 40, flags: "", date: "1-Nov-2026 09:00:00 +0000", subject: "a", messageID: "a0@x"),
            "S: A\(tag + 1) OK",
        ].joined(separator: "\n")
    }

    private static let archiveRead = ThreadAction.modifyLabels(
        add: [], remove: [SystemLabel.inbox, SystemLabel.unread])

    @Test(arguments: [
        (ThreadAction.archive, "Archive"), (.trash, "Trash"), (.reportSpam, "Junk"),
    ])
    func anAccountWithoutTheFolderGetsOneMadeAndTheMailMovesThere(action: ThreadAction, name: String) async throws {
        let index = Self.index()
        let client = IMAPClientTests.client(
            [
                Self.login(listing: ["INBOX", "Sent"]),
                Self.readInbox(tag: 4),
                "C: A6 CREATE \"\(name)\"", "S: A6 OK",
                "C: A7 SUBSCRIBE \"\(name)\"", "S: A7 OK",
                Self.list(["INBOX", "Sent", name], tag: 8),
                "C: A9 UID MOVE 40 \"\(name)\"", "S: * OK [COPYUID 5 40 1] Moved", "S: A9 OK",
            ].joined(separator: "\n"),
            index: index)

        try await client.perform(action, onThread: "a0@x")

        #expect(index.all.map(\.key) == [MessageKey(folder: name, uidValidity: 5, uid: 1).rawValue])
    }

    /// Courier and some Dovecot setups refuse a folder outside INBOX.
    @Test func aServerThatKeepsItsFoldersInsideTheInboxGetsTheNewOneThere() async throws {
        let index = Self.index()
        let folders = ["INBOX", "INBOX.Sent", "INBOX.Drafts"]
        let client = IMAPClientTests.client(
            [
                Self.login(listing: folders, delimiter: "."),
                Self.readInbox(tag: 4),
                #"C: A6 CREATE "INBOX.Archive""#, "S: A6 OK",
                #"C: A7 SUBSCRIBE "INBOX.Archive""#, "S: A7 OK",
                Self.list(folders + ["INBOX.Archive"], tag: 8, delimiter: "."),
                #"C: A9 UID MOVE 40 "INBOX.Archive""#, "S: * OK [COPYUID 5 40 1] Moved", "S: A9 OK",
            ].joined(separator: "\n"),
            index: index)

        try await client.perform(.archive, onThread: "a0@x")

        #expect(index.all.map(\.key) == [MessageKey(folder: "INBOX.Archive", uidValidity: 5, uid: 1).rawValue])
    }

    /// A server that refuses the folder beside the Inbox and takes it inside.
    @Test func theFolderIsMadeInsideTheInboxWhenTheServerRefusesItBeside() async throws {
        let index = Self.index()
        let client = IMAPClientTests.client(
            [
                Self.login(listing: ["INBOX", "Sent"]),
                Self.readInbox(tag: 4),
                #"C: A6 CREATE "Archive""#, "S: A6 NO [NOPERM] Not here",
                #"C: A7 CREATE "INBOX/Archive""#, "S: A7 OK",
                #"C: A8 SUBSCRIBE "INBOX/Archive""#, "S: A8 OK",
                Self.list(["INBOX", "Sent", "INBOX/Archive"], tag: 9),
                #"C: A10 UID MOVE 40 "INBOX/Archive""#, "S: * OK [COPYUID 5 40 1] Moved", "S: A10 OK",
            ].joined(separator: "\n"),
            index: index)

        try await client.perform(.archive, onThread: "a0@x")

        #expect(index.all.map(\.key).contains(MessageKey(folder: "INBOX/Archive", uidValidity: 5, uid: 1).rawValue))
    }

    /// A folder made inside the Inbox has to be known for its role when it is listed, whatever separates the
    /// server's folder names. Unrecognised, it would be made and left unused, and the action rejected every time.
    @Test func aFolderMadeInsideTheInboxIsUsedWhateverTheServersDelimiter() async throws {
        let index = Self.index()
        let client = IMAPClientTests.client(
            [
                Self.login(listing: ["INBOX"], delimiter: "^"),
                Self.readInbox(tag: 4),
                #"C: A6 CREATE "Archive""#, "S: A6 NO [NOPERM] Not here",
                #"C: A7 CREATE "INBOX^Archive""#, "S: A7 OK",
                #"C: A8 SUBSCRIBE "INBOX^Archive""#, "S: A8 OK",
                Self.list(["INBOX", "INBOX^Archive"], tag: 9, delimiter: "^"),
                #"C: A10 UID MOVE 40 "INBOX^Archive""#, "S: * OK [COPYUID 5 40 1] Moved", "S: A10 OK",
            ].joined(separator: "\n"),
            index: index)

        try await client.perform(.archive, onThread: "a0@x")

        #expect(index.all.map(\.key).contains(MessageKey(folder: "INBOX^Archive", uidValidity: 5, uid: 1).rawValue))
    }

    /// Roundcube and other webmail list only the folders an account is subscribed to, so a folder made here is
    /// subscribed to, or the mail filed in it would be out of sight there. The folder is there either way: a server
    /// that refuses the subscription, or has none, still gets the mail.
    @Test(arguments: ["NO [CANNOT] No subscriptions here", "BAD Unknown command"])
    func aRefusedSubscriptionChangesNothing(refusal: String) async throws {
        let index = Self.index()
        let client = IMAPClientTests.client(
            [
                Self.login(listing: ["INBOX", "Sent"]),
                Self.readInbox(tag: 4),
                #"C: A6 CREATE "Archive""#, "S: A6 OK",
                #"C: A7 SUBSCRIBE "Archive""#, "S: A7 \(refusal)",
                Self.list(["INBOX", "Sent", "Archive"], tag: 8),
                #"C: A9 UID MOVE 40 "Archive""#, "S: * OK [COPYUID 5 40 1] Moved", "S: A9 OK",
            ].joined(separator: "\n"),
            index: index)

        try await client.perform(.archive, onThread: "a0@x")

        #expect(index.all.map(\.key) == [MessageKey(folder: "Archive", uidValidity: 5, uid: 1).rawValue])
    }

    /// A server without special-use attributes that names its folders in German already has an archive and a
    /// wastebasket, so no second one is made beside them.
    @Test(arguments: [(ThreadAction.archive, "Archiv"), (.trash, "Papierkorb")])
    func aFolderNamedForTheRoleInAnotherLanguageIsUsed(action: ThreadAction, name: String) async throws {
        let index = Self.index()
        let client = IMAPClientTests.client(
            [
                Self.login(listing: ["INBOX", "Gesendet", "Papierkorb", "Archiv"]),
                Self.readInbox(tag: 4),
                "C: A6 UID MOVE 40 \"\(name)\"", "S: * OK [COPYUID 5 40 1] Moved", "S: A6 OK",
            ].joined(separator: "\n"),
            index: index)

        try await client.perform(action, onThread: "a0@x")

        #expect(index.all.map(\.key) == [MessageKey(folder: name, uidValidity: 5, uid: 1).rawValue])
    }

    /// The outbox undoes a rejected action where the reader sees it. The folder is asked for before the message is
    /// marked read, so a refusal leaves the message as it was.
    @Test func aServerThatWontMakeTheFolderRejectsTheActionAndChangesNothing() async throws {
        let index = Self.index()
        let client = IMAPClientTests.client(
            [
                Self.login(listing: ["INBOX", "Sent"]),
                Self.readInbox(tag: 4),
                #"C: A6 CREATE "Archive""#, "S: A6 NO [NOPERM] Not here",
                #"C: A7 CREATE "INBOX/Archive""#, "S: A7 NO [NOPERM] Nor here",
            ].joined(separator: "\n"),
            index: index)

        await #expect(throws: ProviderError.rejected) { try await client.perform(Self.archiveRead, onThread: "a0@x") }
        #expect(index.all.map(\.key) == [Self.inboxKey])
    }

    /// A thread in two folders: marking it read changes the copy in Alpha, and archiving it moves the Inbox's. With
    /// nowhere to archive to, neither happens.
    @Test func anActionRejectedForOneFolderChangesNothingInAnother() async throws {
        let alphaKey = MessageKey(folder: "Alpha", uidValidity: 4, uid: 2).rawValue
        let index = Self.index()
        try index.record(
            [MessageIndexEntry(key: alphaKey, threadID: "a0@x", internetMessageID: "a1@x")],
            account: IMAPClientTests.account)
        let client = IMAPClientTests.client(
            [
                Self.login(listing: ["INBOX", "Alpha", "Sent"]),
                Self.readInbox(tag: 4),
                IMAPClientTests.select("Alpha", tag: 6, uidValidity: 4),
                "C: A7 UID FETCH 2 (UID FLAGS INTERNALDATE ENVELOPE BODY.PEEK[HEADER.FIELDS (REFERENCES CONTENT-TYPE CONTENT-TRANSFER-ENCODING)] BODY.PEEK[TEXT]<0.2048>)",
                IMAPClientTests.header(
                    uid: 2, flags: "", date: "2-Nov-2026 09:00:00 +0000", subject: "a", messageID: "a1@x"),
                "S: A7 OK",
                #"C: A8 CREATE "Archive""#, "S: A8 NO [NOPERM] Not here",
                #"C: A9 CREATE "INBOX/Archive""#, "S: A9 NO [NOPERM] Nor here",
            ].joined(separator: "\n"),
            index: index)

        await #expect(throws: ProviderError.rejected) { try await client.perform(Self.archiveRead, onThread: "a0@x") }
        #expect(Set(index.all.map(\.key)) == [Self.inboxKey, alphaKey])
    }

    /// Only role folders are made. A user's folder that is gone was deleted, and filing mail under it would bring it
    /// back.
    @Test(arguments: [
        ThreadAction.move(to: .label("Receipts"), from: .inbox), .modifyLabels(add: ["Receipts"], remove: []),
    ])
    func filingUnderAUsersFolderThatIsGoneIsRejected(action: ThreadAction) async throws {
        let index = Self.index()
        let client = IMAPClientTests.client(
            Self.login(listing: ["INBOX", "Sent"]) + "\n" + Self.readInbox(tag: 4), index: index)

        await #expect(throws: ProviderError.rejected) { try await client.perform(action, onThread: "a0@x") }
        #expect(index.all.map(\.key) == [Self.inboxKey])
    }

    /// The device has already dropped the thread, and nothing changed at the server for a sync to report, so a
    /// Delete Forever that found no copy in Trash has to say so for the thread to come back.
    @Test func deleteForeverThatFindsNothingInTrashIsRejected() async throws {
        let index = Self.index()
        let client = IMAPClientTests.client(
            Self.login(listing: ["INBOX", "Trash"], roles: ["Trash": #"\Trash"#]) + "\n" + Self.readInbox(tag: 4),
            index: index)

        await #expect(throws: ProviderError.rejected) { try await client.perform(.deleteForever, onThread: "a0@x") }
        #expect(index.all.map(\.key) == [Self.inboxKey])
    }
}
