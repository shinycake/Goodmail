import MailCore

/// The account's folders as Goodmail's labels. IMAP files each message in one folder, so the folder gives it its
/// one label: a role folder its `SystemLabel`, Archive none (archived mail is only in All Mail), and any other folder
/// its wire name. STARRED and UNREAD are flags, so they span folders.
struct Folders: Sendable {
    /// The folders that hold messages of their own.
    let all: [IMAPMailbox]

    init(_ mailboxes: [IMAPMailbox]) {
        let selectable = mailboxes.filter { $0.isSelectable && !$0.isVirtual }
        // A role no folder is marked with goes to the folder with the best known name for it (`RoleFolderNames`),
        // wherever the server lists it: by the listing's order, the role would move with every reordering.
        let marked = Set(selectable.compactMap(\.role))
        let named = selectable.compactMap { folder -> (wireName: String, named: IMAPMailbox.NamedRole)? in
            guard folder.role == nil, let named = folder.namedRole, !marked.contains(named.role) else { return nil }
            return (folder.wireName, named)
        }
        let best = Dictionary(grouping: named, by: \.named.role).values.compactMap { candidates in
            candidates.min { ($0.named.rank, $0.wireName) < ($1.named.rank, $1.wireName) }
        }
        let roles = Dictionary(best.map { ($0.wireName, $0.named.role) }) { first, _ in first }
        all = selectable.map { folder in
            var folder = folder
            folder.role = folder.role ?? roles[folder.wireName]
            return folder
        }
    }

    static func label(of folder: IMAPMailbox) -> String? {
        switch folder.role {
        case .inbox: SystemLabel.inbox
        case .sent: SystemLabel.sent
        case .drafts: SystemLabel.draft
        case .trash: SystemLabel.trash
        case .junk: SystemLabel.spam
        case .archive: nil
        case nil: folder.wireName
        }
    }

    func contains(_ wireName: String) -> Bool {
        all.contains { $0.wireName == wireName }
    }

    func label(ofFolderNamed wireName: String) -> String? {
        all.first { $0.wireName == wireName }.flatMap(Self.label)
    }

    /// The folder a message moves to for `label`: Archive for none.
    func folder(for label: String?) -> IMAPMailbox? {
        guard let label else { return all.first { $0.role == .archive } }
        return all.first { Self.label(of: $0) == label }
    }

    /// The folders that hold `label`'s threads, and the flag that marks them there. `nil` is All Mail.
    func search(for label: String?) -> (folders: [IMAPMailbox], flag: IMAPSearch.Flag?) {
        switch label {
        case nil: (allMail, nil)
        case SystemLabel.starred: (allMail, .flagged)
        case SystemLabel.unread: (allMail, .unseen)
        case let label?: (all.filter { Self.label(of: $0) == label }, nil)
        }
    }

    /// Every folder outside Spam and Trash.
    private var allMail: [IMAPMailbox] {
        all.filter { $0.role != .junk && $0.role != .trash }
    }

    var labels: [MailLabel] {
        let folders = all.compactMap { folder in
            Self.label(of: folder).map {
                MailLabel(id: $0, name: folder.name, kind: folder.role == nil ? .user : .system)
            }
        }
        return folders + [
            MailLabel(id: SystemLabel.starred, name: "Starred", kind: .system),
            MailLabel(id: SystemLabel.unread, name: "Unread", kind: .system),
        ]
    }

    /// The labels a message has in `folder` with these IMAP flags.
    static func labelIDs(folderLabel: String?, flags: Set<String>) -> Set<String> {
        var labels = Set([folderLabel].compactMap(\.self))
        if flags.contains(#"\Flagged"#) { labels.insert(SystemLabel.starred) }
        if !flags.contains(#"\Seen"#) { labels.insert(SystemLabel.unread) }
        return labels
    }
}
