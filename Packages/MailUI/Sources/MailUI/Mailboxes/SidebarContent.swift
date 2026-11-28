import MailCore

/// What the rows of the mailboxes list say now: each mailbox's row by where it leads, and each section's unread
/// threads, which its header shows while folded.
///
/// The list knows a row by what it is (`SidebarRow`), never by what it says. So a new unread count is the same row
/// saying something else: it stays where it is, selected and unfolded as it was, and is drawn again. Were the count
/// part of what the row is, every new message would take one row out of the list and put another in.
nonisolated struct SidebarContent: Equatable, Sendable {
    private(set) var items: [MailboxesViewModel.Destination: MailboxesViewModel.Item] = [:]
    private(set) var unread: [MailboxesViewModel.Section: Int] = [:]

    /// Before the first rows.
    init() {}

    init(_ groups: [MailboxesViewModel.Group]) {
        for group in groups {
            unread[group.section] = group.unread
            for item in group.items { items[item.destination] = item }
            for item in group.children.values.joined() { items[item.destination] = item }
        }
    }

    /// The rows that say something else than they did in `old`, to draw again where they are. A row `old` didn't
    /// have is not among them: it is drawn from this as it comes in.
    func changed(since old: SidebarContent) -> Set<SidebarRow> {
        let mailboxes = items.filter { destination, item in old.items[destination].map { $0 != item } ?? false }
        let headers = unread.filter { section, count in old.unread[section].map { $0 != count } ?? false }
        return Set(mailboxes.keys.map(SidebarRow.mailbox)).union(headers.keys.map(SidebarRow.header))
    }
}
