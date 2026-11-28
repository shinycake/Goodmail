import Foundation
import MailCore
import Testing

@testable import IMAPProvider

struct FoldersTests {
    private func mailbox(_ name: String, attribute: String? = nil, delimiter: String = "/") throws -> IMAPMailbox {
        let line = #"* LIST (\HasNoChildren\#(attribute.map { " " + $0 } ?? "")) "\#(delimiter)" "\#(name)""#
        guard case .data(let values) = try IMAPParser.response(from: Data((line + "\r\n").utf8)) else {
            throw IMAPError.closed
        }
        return try #require(IMAPMailbox(listResponse: values))
    }

    @Test func iCloudsUnmarkedFoldersTakeTheirRoleFromTheirName() throws {
        let folders = Folders([
            try mailbox("INBOX"), try mailbox("Sent Messages", attribute: #"\Sent"#),
            try mailbox("Deleted Messages", attribute: #"\Trash"#), try mailbox("Drafts"), try mailbox("Junk"),
            try mailbox("Archive"), try mailbox("Receipts"),
        ])
        #expect(folders.all.map(\.role) == [.inbox, .sent, .trash, .drafts, .junk, .archive, nil])
        #expect(folders.folder(for: SystemLabel.draft)?.wireName == "Drafts")
        #expect(folders.folder(for: nil)?.wireName == "Archive", "archiving moves to Archive")
        #expect(
            folders.search(for: nil).folders.map(\.wireName) == [
                "INBOX", "Sent Messages", "Drafts", "Archive", "Receipts",
            ])
    }

    @Test func aMarkedFolderKeepsItsRoleOverAFolderNamedForIt() throws {
        let folders = Folders([try mailbox("Drafts"), try mailbox("Brouillons", attribute: #"\Drafts"#)])
        #expect(folders.all.map(\.role) == [nil, .drafts])
        #expect(folders.folder(for: SystemLabel.draft)?.wireName == "Brouillons")
    }

    @Test func otherServersRoleFoldersAreFoundByTheirUsualNames() throws {
        let folders = Folders(
            try ["INBOX", "Sent Items", "Deleted Items", "Junk E-mail", "Drafts", "Archive", "Sent", "Receipts"]
                .map { try mailbox($0) })
        #expect(
            folders.all.map(\.role) == [.inbox, nil, .trash, .junk, .drafts, .archive, .sent, nil],
            "Sent, the server's own name, has the role over Sent Items, though it is listed after")

        let nested = Folders(
            try ["INBOX", "INBOX.Sent", "INBOX.Trash", "INBOX.spam"].map { try mailbox($0, delimiter: ".") })
        #expect(nested.folder(for: SystemLabel.sent)?.wireName == "INBOX.Sent")
        #expect(nested.folder(for: SystemLabel.trash)?.wireName == "INBOX.Trash")
        #expect(nested.folder(for: SystemLabel.spam)?.wireName == "INBOX.spam")
    }

    /// A folder's name is read as people do, not as the wire spells it in modified UTF-7, in whatever case.
    @Test(arguments: [
        ("Archiv", IMAPMailbox.Role.archive), ("Papierkorb", .trash), ("Gel&APY-schte Elemente", .trash),
        ("&AMk-l&AOk-ments supprim&AOk-s", .trash), ("Corbeille", .trash), ("Papelera", .trash), ("Cestino", .trash),
        ("PRULLENBAK", .trash), ("&BeQF6AXZBdgF2QXd- &BekF4AXeBdcF5wXV-", .trash), ("Courrier ind&AOk-sirable", .junk),
        ("Posta indesiderata", .junk), ("&BdMF1QXQBeg- &BdYF0QXc-", .junk), ("Archivio", .archive),
        ("INBOX/Archief", .archive), ("&BdAF6AXbBdkF1QXf-", .archive),
    ])
    func archiveTrashAndJunkAreKnownByTheirNamesInOtherLanguages(wireName: String, role: IMAPMailbox.Role) throws {
        let folders = Folders([try mailbox("INBOX"), try mailbox(wireName)])
        #expect(folders.all.map(\.role) == [.inbox, role])
    }

    /// An account can have two folders named for one role, as one that archived to Archive and also has an Archiv.
    /// The role goes to the better known name, whichever the server lists first: a role that followed the listing's
    /// order would change with every reordering. The name servers give the folder themselves comes first, then the
    /// names other mail clients create, then the localized ones.
    @Test(arguments: [
        ("Sent", "Sent Items"), ("Sent", "Sent Messages"), ("Sent Items", "Sent Mail"),
        ("Trash", "Deleted Items"), ("Trash", "Deleted Messages"), ("Deleted Messages", "Deleted"),
        ("Trash", "Papierkorb"), ("Deleted Items", "Corbeille"),
        ("Junk", "Spam"), ("Spam", "Junk E-mail"), ("Bulk Mail", "Spamverdacht"),
        ("Archive", "Archives"), ("Archive", "Archiv"), ("Archives", "Archivio"), ("Drafts", "Draft"),
        // The same name twice: the one beside the Inbox, not the one inside it.
        ("Archive", "INBOX/Archive"), ("Trash", "INBOX/Trash"),
    ])
    func ofTwoFoldersNamedForARoleTheBetterKnownNameHasIt(preferred: String, other: String) throws {
        for names in [[preferred, other], [other, preferred]] {
            let folders = Folders(try (["INBOX"] + names).map { try mailbox($0) })
            let roles = Dictionary(uniqueKeysWithValues: folders.all.map { ($0.wireName, $0.role) })
            #expect(roles[preferred] != .some(nil), "listed as \(names)")
            #expect(roles[other] == .some(nil), "listed as \(names)")
        }
    }

    /// A folder inside the Inbox is named after the Inbox and the server's delimiter, whatever that is.
    @Test(arguments: [".", "/", "^", "\\\\"])
    func aRoleFolderInsideTheInboxIsKnownByTheServersDelimiter(delimiter: String) throws {
        let wire = delimiter.replacing("\\\\", with: "\\")
        let folders = Folders([
            try mailbox("INBOX", delimiter: delimiter),
            try mailbox("INBOX\(delimiter)Archive", delimiter: delimiter),
            try mailbox("INBOX\(delimiter)Trash", delimiter: delimiter),
        ])
        #expect(folders.all.map(\.role) == [.inbox, .archive, .trash])
        #expect(folders.newFolderNames(for: SystemLabel.spam) == ["INBOX\(wire)Junk", "Junk"])
    }

    @Test func aFolderThatIsNeededIsNamedForItsRoleBesideTheAccountsOthers() throws {
        let top = Folders(try ["INBOX", "Sent", "Receipts"].map { try mailbox($0) })
        #expect(top.newFolderNames(for: nil) == ["Archive", "INBOX/Archive"])
        #expect(top.newFolderNames(for: SystemLabel.trash) == ["Trash", "INBOX/Trash"])
        #expect(top.newFolderNames(for: SystemLabel.spam) == ["Junk", "INBOX/Junk"])
        for name in top.newFolderNames(for: nil) + top.newFolderNames(for: SystemLabel.trash) {
            #expect(Folders([try mailbox(name)]).all.first?.role != nil, "the next LIST gives \(name) its role")
        }

        let nested = Folders(try ["INBOX", "INBOX/Sent", "INBOX/Receipts"].map { try mailbox($0) })
        #expect(nested.newFolderNames(for: nil) == ["INBOX/Archive", "Archive"])
        #expect(Folders([try mailbox("INBOX")]).newFolderNames(for: nil) == ["Archive", "INBOX/Archive"])
    }

    @Test(arguments: [SystemLabel.inbox, SystemLabel.sent, SystemLabel.draft, "Receipts"])
    func noOtherFolderIsMade(label: String) throws {
        #expect(Folders([try mailbox("INBOX")]).newFolderNames(for: label).isEmpty)
    }
}
