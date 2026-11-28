import MailCore

/// What mail servers call their role folders. Servers without special-use attributes (RFC 6154), and iCloud for all
/// but Sent and Trash, leave roles unmarked, so a folder's name is all that says what it is for.
extension IMAPMailbox {
    /// A role read from a folder's name.
    struct NamedRole: Equatable, Sendable {
        var role: Role
        /// How well known the name is for the role, the best known first.
        var rank: Int
    }

    /// The role this folder's name gives it, as iCloud, Exchange, Dovecot, Yahoo and the rest name their role
    /// folders. Courier and some Dovecot setups keep every folder inside INBOX, as `INBOX.Sent`: such a folder ranks
    /// after one of the same name beside the Inbox.
    ///
    /// Inside the Inbox is after `INBOX` and the server's own delimiter, which is what a folder made there is named
    /// with (`Folders.newFolderNames(for:)`): unrecognised, it would be made, left unused and asked for again. A `.`
    /// or `/` counts whatever the delimiter, as it did before the delimiter was read.
    var namedRole: NamedRole? {
        let name = name.lowercased()
        let inside = ([delimiter].compactMap(\.self) + [".", "/"]).map { "inbox" + $0.lowercased() }
            .first(where: name.hasPrefix)
        guard let known = Role.byName[inside.map { String(name.dropFirst($0.count)) } ?? name] else { return nil }
        return NamedRole(role: known.role, rank: known.rank * 2 + (inside == nil ? 0 : 1))
    }
}

extension IMAPMailbox.Role {
    fileprivate static let byName = Dictionary(
        uniqueKeysWithValues: names.flatMap { role, names in
            names.enumerated().map { rank, name in (name, IMAPMailbox.NamedRole(role: role, rank: rank)) }
        })

    /// Lower-cased, the best known first: when two unmarked folders are named for one role, the earlier name has it
    /// (`Folders`).
    ///
    /// First comes the name servers give the folder themselves: `sent`, `trash`, `drafts`, `junk`, `archive`. It is
    /// where the server's own delivery, filters and webmail file mail, so it is the folder the account's other
    /// clients see used. Then the names other mail clients create beside it, as Outlook's `Sent Items` and Apple
    /// Mail's `Sent Messages`, then the localized ones.
    ///
    /// Builds before this gave the role to whichever such folder the server listed first. So an account with two
    /// unmarked folders named for one role may see the role move once with this build, to the better known name;
    /// from then on it stays there however the server orders its listing.
    ///
    /// Archive, Trash and Junk are the folders an action makes when an account has none
    /// (`Folders.newFolderNames(for:)`), so they are also known by the names Exchange and the large hosts give them in
    /// German, French, Spanish, Portuguese, Italian, Dutch and Hebrew: a second archive beside `Archiv` would split
    /// the account's mail between the two.
    private static let names: [(IMAPMailbox.Role, [String])] = [
        (.sent, ["sent", "sent items", "sent messages", "sent mail"]),
        (.drafts, ["drafts", "draft"]),
        (
            .trash,
            [
                "trash", "deleted items", "deleted messages", "deleted",
                "papierkorb", "gelöschte elemente", "gelöscht",
                "corbeille", "éléments supprimés",
                "papelera", "elementos eliminados",
                "lixo", "lixeira", "itens eliminados", "itens excluídos",
                "cestino", "posta eliminata",
                "prullenbak", "verwijderde items",
                "אשפה", "פריטים שנמחקו",
            ]
        ),
        (
            .junk,
            [
                "junk", "spam", "junk e-mail", "junk email", "bulk mail",
                "junk-e-mail", "spamverdacht",
                "courrier indésirable", "indésirables",
                "correo no deseado",
                "lixo eletrônico", "lixo eletrónico",
                "posta indesiderata",
                "ongewenste e-mail",
                "דואר זבל",
            ]
        ),
        (.archive, ["archive", "archives", "archiv", "archivo", "arquivo", "archivio", "archief", "ארכיון"]),
    ]
}

extension Folders {
    /// The wire names to try, in turn, for a new folder that holds `label`'s messages: for Archive (no label), Trash
    /// and Spam, which an action moves mail to. Empty for any other label: the Inbox is always there, nothing moves
    /// to Sent or Drafts, and a user's folder that is gone was deleted.
    ///
    /// Each name is one `IMAPMailbox.namedRole` knows, so the folder has its role the next time the folders are
    /// listed.
    /// It goes where the account's other folders are, inside INBOX on a server that keeps them there, and the other
    /// place is tried after: an account with nothing but an Inbox doesn't say which its server allows.
    func newFolderNames(for label: String?) -> [String] {
        let name: String
        switch label {
        case nil: name = "Archive"
        case SystemLabel.trash?: name = "Trash"
        case SystemLabel.spam?: name = "Junk"
        default: return []
        }
        guard let inbox = all.first(where: { $0.role == .inbox }), let delimiter = inbox.delimiter else {
            return [name]
        }
        let insideInbox = inbox.wireName + delimiter
        let others = all.filter { $0.role != .inbox }
        let nests = !others.isEmpty && others.allSatisfy { $0.wireName.hasPrefix(insideInbox) }
        return nests ? [insideInbox + name, name] : [name, insideInbox + name]
    }
}
