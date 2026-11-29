/// What a mailbox list has picked. On touch the list either reads one thread or is in Select mode; with a pointer the
/// two merge, so one picked row is the open conversation and several are what the toolbar and menus act on.
///
/// The transitions are pure: each takes the list's rows, top to bottom, and returns the next value. The pointer ones
/// never leave `several` holding one row or none, which reads that row or nothing instead. Select mode on touch may
/// hold any number, since it stays on until Done, and so may a pointer's several once rows leave from under it.
public enum ListSelection: Hashable, Sendable {
    case none
    /// One conversation, shown in the reader.
    case reading(ThreadSummary.ID)
    /// Several, chosen in Select mode on touch or with ⌘ and ⇧ on a desktop. The reader shows how many. `anchor` is
    /// where ⇧ extends from and Escape goes back to; Select mode on touch has none. The anchor's row and kept rows are
    /// among the ids.
    case several(Set<ThreadSummary.ID>, anchor: Anchor?)

    /// Where ⇧ extends a pointer's pick from, as in Mail and the Finder.
    public struct Anchor: Hashable, Sendable {
        /// The last row clicked on its own or with ⌘: ⇧ extends from it and Escape goes back to it.
        public let row: ThreadSummary.ID
        /// The far end of the range from `row`, which ⇧ and the arrows move.
        public let head: ThreadSummary.ID
        /// What was already picked when `row` was ⌘-clicked, or all of it after Select All. It stays picked beside the
        /// range.
        public let kept: Set<ThreadSummary.ID>

        /// An anchor at `row`, its range reaching `head`, keeping `kept` beside it.
        public static func at(
            _ row: ThreadSummary.ID, to head: ThreadSummary.ID? = nil, keeping kept: Set<ThreadSummary.ID> = []
        ) -> Anchor {
            Anchor(row: row, head: head ?? row, kept: kept)
        }

        /// The anchor once `left` no longer count, as when they leave the list or ⌘ takes them away, with `picked`
        /// still picked, or `nil` when its row is among them. They are no longer kept. A head among them goes back to
        /// the anchor's row, keeping what is still picked, so ⇧ goes on from there without losing any of it.
        func dropping(_ left: Set<ThreadSummary.ID>, picked: Set<ThreadSummary.ID>) -> Anchor? {
            guard !left.contains(row) else { return nil }
            guard !left.contains(head) else { return .at(row, keeping: picked.subtracting([row])) }
            return .at(row, to: head, keeping: kept.subtracting(left))
        }
    }

    /// How a click picks a row.
    public enum Click: Sendable {
        /// Reads the row alone.
        case plain
        /// ⌘: adds the row, or takes it away.
        case toggle
        /// ⇧: picks every row from the anchor to this one.
        case extend
    }

    /// Every picked row.
    public var ids: Set<ThreadSummary.ID> {
        switch self {
        case .none: []
        case .reading(let id): [id]
        case .several(let ids, _): ids
        }
    }

    /// The picked rows in the order of `rows`, leaving out any not among them.
    public func ids(in rows: [ThreadSummary.ID]) -> [ThreadSummary.ID] {
        let ids = ids
        return rows.filter(ids.contains)
    }

    /// Where ⇧ extends from: the row being read, or the anchor of several.
    private var anchor: Anchor? {
        switch self {
        case .none: nil
        case .reading(let id): .at(id)
        case .several(_, let anchor): anchor
        }
    }

    // MARK: Pointer and keys

    /// After a click on `row`.
    public func clicking(_ row: ThreadSummary.ID, _ click: Click, in rows: [ThreadSummary.ID]) -> ListSelection {
        switch click {
        case .plain:
            return .reading(row)
        case .toggle:
            // Only listed rows: a conversation still read after its row left isn't picked along.
            var ids = Set(ids(in: rows))
            guard ids.remove(row) == nil else {
                return .picked(ids, anchor: anchor?.dropping([row], picked: ids))
            }
            return .picked(ids.union([row]), anchor: .at(row, keeping: ids))
        case .extend:
            guard let anchor, let from = rows.firstIndex(of: anchor.row), let to = rows.firstIndex(of: row) else {
                return .reading(row)
            }
            return Self.extending(anchor, from: from, to: to, in: rows)
        }
    }

    /// After ↓ (`offset` 1) or ↑ (-1), with ⇧ when `extending`. Stops at either end of the list. A conversation read
    /// whose row has left since, as a read one leaves an Unread smart mailbox, moves from where it was in `trail`, the
    /// rows as they were when it was picked, as Next and Previous Conversation do.
    public func moving(
        _ offset: Int, extending: Bool, in rows: [ThreadSummary.ID], trail: [ThreadSummary.ID] = []
    ) -> ListSelection {
        let indices = ids(in: rows).compactMap(rows.firstIndex(of:))
        guard let top = indices.min(), let bottom = indices.max() else {
            if case .reading(let read) = self, trail.contains(read) {
                let step: WindowNavigation.Step = offset > 0 ? .next : .previous
                return step.neighbor(of: read, in: trail, listed: Set(rows)).map(ListSelection.reading) ?? self
            }
            return rows.first.map(ListSelection.reading) ?? .none
        }
        func clamped(_ index: Int) -> Int { min(max(index, 0), rows.count - 1) }
        guard extending, let anchor, let from = rows.firstIndex(of: anchor.row) else {
            // Plain arrows leave several from their edge in the direction of travel.
            return .reading(rows[clamped((offset > 0 ? bottom : top) + offset)])
        }
        // ⇧ moves the range's far end, or from the anchor when that end has left.
        let head = rows.firstIndex(of: anchor.head) ?? from
        return Self.extending(anchor, from: from, to: clamped(head + offset), in: rows)
    }

    /// After Select All: every row, keeping the anchor's row. All of them are kept, so ⇧ adds to them.
    public func selectingAll(in rows: [ThreadSummary.ID]) -> ListSelection {
        let row = anchor.map(\.row).flatMap { rows.contains($0) ? $0 : nil } ?? rows.first
        return .picked(Set(rows), anchor: row.map { .at($0, keeping: Set(rows).subtracting([$0])) })
    }

    /// After Escape: several drop back to the anchor alone.
    public var dropped: ListSelection {
        guard case .several(_, let anchor) = self else { return self }
        return anchor.map { .reading($0.row) } ?? .none
    }

    /// What a menu opened on `row` acts on: the whole pick when the row is in it, otherwise that row alone.
    public func acting(on row: ThreadSummary.ID) -> Set<ThreadSummary.ID> {
        let ids = ids
        return ids.contains(row) ? ids : [row]
    }

    // MARK: Select mode on touch

    /// Select mode's pick of `rows` and no others: none as it begins, every row after Select All. Select mode has no
    /// anchor and stays several however few are picked.
    public static func selecting(_ rows: [ThreadSummary.ID]) -> ListSelection {
        .several(Set(rows), anchor: nil)
    }

    /// After a tap in Select mode picked `row`, or with `picked` false took it away. It starts from nothing unless
    /// several were picked already.
    public func tapping(_ row: ThreadSummary.ID, picked: Bool) -> ListSelection {
        var ids: Set<ThreadSummary.ID> = if case .several(let ids, _) = self { ids } else { [] }
        if picked { ids.insert(row) } else { ids.remove(row) }
        return .several(ids, anchor: nil)
    }

    /// After Select mode ended: nothing stays picked. A conversation being read stays read, as when Select mode
    /// wasn't on.
    public var doneSelecting: ListSelection {
        if case .several = self { .none } else { self }
    }

    // MARK: Browsing on touch

    /// With no row marked as open, as when the reader comes back to the list in a narrow window. Several stay picked.
    public var notReading: ListSelection {
        if case .reading = self { .none } else { self }
    }

    // MARK: Rows leaving

    /// After `left`, rows that were listed, left the list: they are dropped and nothing else moves, so the reader stays
    /// on a conversation whatever takes its row away (R6). The conversation being read stays read while its row is
    /// gone, since the reader still shows it: its row is marked again when it comes back, as after Undo. Picked rows
    /// that aren't listed yet stay picked until they come and go, as rows Undo brings back (`picking`). Several stay
    /// several however few are left: Select mode stays on until Done.
    public func dropping(_ left: Set<ThreadSummary.ID>) -> ListSelection {
        switch self {
        case .none, .reading:
            return self
        case .several(let ids, let anchor):
            let kept = ids.subtracting(left)
            return .several(kept, anchor: anchor?.dropping(left, picked: kept))
        }
    }

    /// A pointer's pick of `rows`, top to bottom, anchored at the first with its range reaching the last: one is read,
    /// none is nothing.
    public static func picking(_ rows: [ThreadSummary.ID]) -> ListSelection {
        guard let first = rows.first, let last = rows.last else { return .none }
        return picked(Set(rows), anchor: .at(first, to: last))
    }

    // MARK: Helpers

    /// A pointer's pick of `ids`: one is read, none is nothing.
    private static func picked(_ ids: Set<ThreadSummary.ID>, anchor: Anchor?) -> ListSelection {
        guard ids.count > 1 else { return ids.first.map(ListSelection.reading) ?? .none }
        return .several(ids, anchor: anchor)
    }

    /// ⇧'s pick: what `anchor` keeps, and the rows from its row at `from` to the head at `to`, either way round.
    private static func extending(_ anchor: Anchor, from: Int, to: Int, in rows: [ThreadSummary.ID]) -> ListSelection {
        let range = rows[min(from, to)...max(from, to)]
        return picked(anchor.kept.union(range), anchor: .at(anchor.row, to: rows[to], keeping: anchor.kept))
    }
}
