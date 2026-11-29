import MailCore

/// What Select mode's bars say about the pick: how many threads are picked, whether that is every one, and what the
/// toolbar offers for them.
nonisolated struct SelectionChrome {
    /// How many of the listed threads are picked.
    let count: Int
    /// Whether every listed thread is picked, which turns Select All into Deselect All.
    let everyRowPicked: Bool
    /// The toolbar's actions for the picked threads. With none picked, what the list as a whole allows, which shows
    /// disabled so the toolbar doesn't jump as the first row is picked.
    let actions: [ThreadAction]
    /// What takes the threads out of the way, which is what selecting is most for.
    let away: [ThreadAction]
    /// Whether the threads belong to one account, as the label picker needs: labels belong to an account.
    let oneAccount: Bool
    let canSnooze: Bool
    /// Pin for the threads unless all are pinned already, then Unpin; `nil` in a list that shows no pins.
    let pin: Bool?
    let inTrash: Bool

    var isEmpty: Bool { count == 0 }

    /// Whether `action`'s button empties Trash: Delete Forever there, with nothing picked to delete.
    func emptiesTrash(with action: ThreadAction) -> Bool {
        action == .deleteForever && isEmpty && inTrash
    }

    /// Whether `action`'s button can be tapped: with something picked, or when it empties Trash.
    func allows(_ action: ThreadAction) -> Bool {
        !isEmpty || emptiesTrash(with: action)
    }

    /// The toolbar's buttons that file the pick rather than act on it.
    enum Organizer: Equatable {
        case labels
        case move
        case snooze
        case pin(Bool)
    }

    /// The organizers in the toolbar's order. Trash leaves out labels, snooze and pins, which mean nothing there,
    /// so its Delete Forever fits without More.
    var organizers: [Organizer] {
        inTrash ? [.move] : [.labels, .move, .snooze] + [pin.map(Organizer.pin)].compactMap(\.self)
    }

    func allows(_ organizer: Organizer) -> Bool {
        switch organizer {
        case .labels: !isEmpty && oneAccount
        case .move, .pin: !isEmpty
        case .snooze: !isEmpty && canSnooze
        }
    }
}

extension MailboxViewModel {
    /// What Select mode's bars say now. It reads the pick and the rows this view model lists, whatever the list has
    /// taken of them so far, and goes over the rows once to find the picked ones however many those are: with every
    /// row of a long mailbox picked, each tap asks again.
    var selectionChrome: SelectionChrome {
        let picked = selection.ids
        let listed = sections.lazy.flatMap(\.threads)
        let pickedThreads = Array(listed.filter { picked.contains($0.id) })
        let threads = pickedThreads.isEmpty ? Array(listed) : pickedThreads
        return SelectionChrome(
            count: pickedThreads.count,
            everyRowPicked: !pickedThreads.isEmpty && pickedThreads.count == rowCount,
            actions: Self.bulkActions(for: threads, in: mailbox),
            away: threads.first.map { ThreadPlace($0, in: mailbox).awayActions } ?? [],
            oneAccount: Set(threads.map(\.id.accountID)).count == 1,
            canSnooze: Self.canSnooze(threads),
            pin: pinning(threads.map(\.id)),
            inTrash: isTrash)
    }
}
