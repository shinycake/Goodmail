import MailCore

/// What a list has picked, and for a conversation read, the rows as they were when it was picked, which place it once
/// its row leaves (`ListSelection.moving`). The trail goes with the pick, so it can't outlive the conversation it
/// was taken for: one picked while its row isn't listed has none.
nonisolated struct ListPick: Equatable, Sendable {
    /// How `several` was entered: a pointer pick counts rows in the detail pane and drops to `.none` when empty,
    /// whereas Select mode stays `.several` until Done.
    enum SeveralMode: Equatable, Sendable {
        case pointer
        case selectMode
    }

    private enum State: Equatable, Sendable {
        case none
        case reading(ThreadSummary.ID, trail: [ThreadSummary.ID])
        case several(Set<ThreadSummary.ID>, anchor: ListSelection.Anchor?, mode: SeveralMode)
    }

    private var state = State.none

    var selection: ListSelection {
        switch state {
        case .none: .none
        case .reading(let id, _): .reading(id)
        case .several(let ids, let anchor, _): .several(ids, anchor: anchor)
        }
    }

    /// The rows when the conversation read was picked; empty unless it was listed then.
    var trail: [ThreadSummary.ID] {
        if case .reading(_, let trail) = state { trail } else { [] }
    }

    /// How `several` was entered when `selection` is `.several`; `nil` otherwise.
    var severalMode: SeveralMode? {
        if case .several(_, _, let mode) = state { mode } else { nil }
    }

    /// The one transition: picks `new` among `rows`. The same pick again changes nothing, so a conversation read
    /// keeps its trail after its row leaves. The rows are asked for only when a conversation is read: listing those of
    /// a 50,000-thread mailbox for each row picked in Select mode showed in every tap.
    mutating func pick(
        _ new: ListSelection, from rows: @autoclosure () -> [ThreadSummary.ID], revealing: Bool = false
    ) {
        let mode: SeveralMode = revealing ? .pointer : .selectMode
        guard new != selection || (severalMode != nil && severalMode != mode) else { return }
        switch new {
        case .none:
            state = .none
        case .reading(let id):
            let rows = rows()
            state = .reading(id, trail: rows.contains(id) ? rows : [])
        case .several(let ids, let anchor):
            state = .several(ids, anchor: anchor, mode: mode)
        }
    }
}
