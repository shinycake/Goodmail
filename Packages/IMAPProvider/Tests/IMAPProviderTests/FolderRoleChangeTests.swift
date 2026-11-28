import Foundation
import MailCore
import Testing

@testable import IMAPProvider

/// A folder gives its messages their label, and the label follows the folder's role. When a folder's role changes,
/// as when the server marks it Trash or a new build learns its name, nothing in the folder changed, so no sync names
/// its threads: the cursor expires, and the sync that follows stores every thread under the labels folders have now.
struct FolderRoleChangeTests {
    /// A CONDSTORE server that lists `folders` with these special-use attributes.
    private static func login(listing folders: [String], roles: [String: String] = [:]) -> String {
        let lines = folders.map { name in
            #"S: * LIST (\HasNoChildren\#(roles[name].map { " " + $0 } ?? "")) "/" "\#(name)""#
        }
        return
            ([
                "S: * OK ready",
                "C: A1 LOGIN \"dana@icloud.com\" \"abcd-efgh-ijkl-mnop\"",
                "S: A1 OK authenticated",
                "C: A2 CAPABILITY",
                "S: * CAPABILITY IMAP4rev1 CONDSTORE",
                "S: A2 OK",
                "C: A3 LIST \"\" \"*\"",
            ] + lines + ["S: A3 OK"]).joined(separator: "\n")
    }

    /// The STATUS of each folder in turn, from tag 4, all as the cursor has them.
    private static func unchanged(_ folders: [String]) -> String {
        folders.enumerated().map { offset, name in
            """
            C: A\(offset + 4) STATUS "\(name)" (MESSAGES UIDNEXT UIDVALIDITY HIGHESTMODSEQ)
            S: * STATUS "\(name)" (MESSAGES 1 UIDNEXT 4 UIDVALIDITY 9 HIGHESTMODSEQ 5)
            S: A\(offset + 4) OK
            """
        }.joined(separator: "\n")
    }

    /// A cursor at which each folder had the label it is listed with.
    private static func cursor(_ labels: KeyValuePairs<String, String?>) -> IMAPCursor {
        let status = IMAPFolderStatus(uidValidity: 9, uidNext: 4, messageCount: 1, highestModSeq: 5)
        return IMAPCursor(
            folders: Dictionary(
                uniqueKeysWithValues: labels.map { name, label in
                    (name, IMAPCursor.Folder(status, label: label, tracking: .modSeq(5)))
                }))
    }

    /// The folder, the attribute the server lists it with, and the label its messages were stored under.
    @Test(arguments: [
        // A user's folder until this build knew the name.
        ("Papierkorb", nil, "Papierkorb"),
        ("Archiv", nil, "Archiv"),
        // The server has marked the folder since, or no longer does.
        ("Old mail", #"\Archive"#, "Old mail"),
        ("Bin", #"\Trash"#, "Bin"),
        ("Bin", nil, SystemLabel.trash),
    ])
    func aFolderWhoseRoleChangedExpiresTheCursor(folder: String, attribute: String?, was: String) async throws {
        let roles = attribute.map { [folder: $0] } ?? [:]
        let client = IMAPClientTests.client(
            Self.login(listing: ["INBOX", folder], roles: roles), index: MemoryIndex())
        let cursor = Self.cursor(["INBOX": SystemLabel.inbox, folder: was])

        await #expect(throws: ProviderError.cursorExpired) {
            try await client.changes(since: cursor.rawValue)
        }
    }

    @Test func foldersWithTheRolesTheyHadAreReadFromTheCursor() async throws {
        let names = ["INBOX", "Papierkorb", "Archiv", "Notes"]
        let client = IMAPClientTests.client(
            Self.login(listing: names) + "\n" + Self.unchanged(names), index: MemoryIndex())
        let cursor = Self.cursor([
            "INBOX": SystemLabel.inbox, "Papierkorb": SystemLabel.trash, "Archiv": nil, "Notes": "Notes",
        ])

        let changes = try await client.changes(since: cursor.rawValue)

        #expect(changes.threadIDs.isEmpty)
        #expect(try IMAPCursor(changes.cursor) == cursor, "the next cursor keeps the labels")
    }

    @Test func aNewCursorKeepsEachFoldersLabel() async throws {
        let names = ["INBOX", "Bin", "Archiv", "Notes"]
        let client = IMAPClientTests.client(
            Self.login(listing: names, roles: ["Bin": #"\Trash"#]) + "\n" + Self.unchanged(names),
            index: MemoryIndex())

        let cursor = try IMAPCursor(try await client.currentCursor())

        #expect(
            cursor
                == Self.cursor(["INBOX": SystemLabel.inbox, "Bin": SystemLabel.trash, "Archiv": nil, "Notes": "Notes"]))
    }
}
