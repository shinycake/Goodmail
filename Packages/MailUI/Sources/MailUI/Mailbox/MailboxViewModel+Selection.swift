import MailCore

/// The ways the list's pick changes. A desktop window picks with clicks and keys, which the reader follows; touch
/// says when Select mode begins and ends and which row each tap picked in it, or which row a tap opened, and opens
/// threads itself. Either way the window says which row is read after an action (`MailboxViewController.mark(reading:)`).
extension MailboxViewModel {
    /// The threads' ids as the list shows them, across its sections, top to bottom.
    var rows: [ThreadSummary.ID] { sections.flatMap(\.threads).map(\.id) }

    /// The conversation the window reads from this list, if any.
    var reading: ThreadSummary.ID? {
        if case .reading(let id) = selection { id } else { nil }
    }

    /// The picked threads, in the list's order.
    var selectedIDs: [ThreadSummary.ID] { selection.ids(in: rows) }

    // MARK: Pointer and keys

    /// A click on `row`, plain or with ⌘ or ⇧.
    func click(_ row: ThreadSummary.ID, _ click: ListSelection.Click) {
        pick(selection.clicking(row, click, in: rows), revealing: true)
    }

    /// What ↓ (`offset` 1) or ↑ (-1), with ⇧ when `extending`, would pick.
    func movedSelection(_ offset: Int, extending: Bool) -> ListSelection {
        selection.moving(offset, extending: extending, in: rows, trail: listPick.trail)
    }

    /// ↓ (`offset` 1) or ↑ (-1), with ⇧ when `extending`.
    func move(_ offset: Int, extending: Bool) {
        pick(movedSelection(offset, extending: extending), revealing: true)
    }

    /// ⌘A, once every thread is listed (`listEveryThreadToSelect`).
    func selectAll() {
        pick(selection.selectingAll(in: rows), revealing: true)
    }

    /// Undo brought back rows an action took from a pointer's pick: they are picked again, top to bottom, at once,
    /// and those not listed yet stay picked as they come back (`ListSelection.dropping`).
    func repick(_ ids: [ThreadSummary.ID]) {
        pick(.picking(ids), revealing: true)
    }

    /// Escape: several drop back to the row they grew from.
    func dropSelection() {
        pick(selection.dropped, revealing: true)
    }

    /// The threads a menu opened on `row` acts on: the whole pick when the row is in it, in the list's order.
    func menuTargets(for row: ThreadSummary.ID) -> [ThreadSummary.ID] {
        let targets = selection.acting(on: row)
        return rows.filter(targets.contains)
    }

    // MARK: Touch

    /// Select mode picks `rows` and no others: none as it begins, and every row or none after Select All and
    /// Deselect All.
    func pick(only rows: [ThreadSummary.ID]) {
        pick(.selecting(rows), revealing: false)
    }

    /// A tap in Select mode picked `row`, or with `picked` false took it away.
    func tapped(_ row: ThreadSummary.ID, picked: Bool) {
        pick(selection.tapping(row, picked: picked), revealing: false)
    }

    /// Select mode ended, which leaves nothing picked.
    func doneSelecting() {
        pick(selection.doneSelecting, revealing: false)
    }

    /// A tap while touch browses opened `row`, which shows as open from the tap on.
    func tappedOpen(_ row: ThreadSummary.ID) {
        pick(.reading(row), revealing: false)
    }

    /// No row shows as open any more on touch: the reader came back to the list in a narrow window, or opened a
    /// search result, whose list marks none. The rows stay as they are, even under a filter; the window says when
    /// the reader has closed (`markReading`).
    func unmarkOpenRow() {
        pick(selection.notReading, revealing: false)
    }

    /// Marks `id` as the conversation the window reads, or with `nil` that it reads none, without opening anything.
    /// It holds at once, listed or not: the filter keeps the row once it is read (`isShown`), so a row that comes
    /// back, as after Undo, lists again and shows as read. With `nil`, several picked stay picked.
    func markReading(_ id: ThreadSummary.ID?) {
        let new: ListSelection
        switch (id, selection) {
        case (let id?, _): new = .reading(id)
        case (nil, .reading): new = .none
        case (nil, .none), (nil, .several): return
        }
        guard new != selection else { return }
        pick(new, revealing: false)
        // Under a filter, this one may come back.
        if filter.isOn { regroup() }
        // Next and Previous read on down the list without scrolling it, so reading near its end reads further.
        if let id, let row = rows.firstIndex(of: id) { show(row: row) }
    }

    // MARK: Rows leaving

    /// After the rows changed from `before`: rows that left drop out of the pick, and nothing opens, whatever took them away. Where
    /// the reader goes after an action is the window's to say (`mark(reading:)`), and sync or another device never
    /// moves it (R6). A pointer pick counts what is left of several beside the list, and nothing once none is.
    func pickAfterRowsChanged(from before: [ThreadSummary.ID]) {
        let kept = selection.dropping(Set(before).subtracting(rows))
        switch (listPick.severalMode, kept) {
        case (.pointer, .several(let ids, _)): pick(ids.isEmpty ? .none : kept, revealing: true)
        default: pick(kept, revealing: false)
        }
    }
}
