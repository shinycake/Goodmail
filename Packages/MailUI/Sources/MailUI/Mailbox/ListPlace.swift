import CoreGraphics
import MailCore

/// The reader's place in a list: the rows on screen and where each sits. Another view of the same rows, as a filter
/// makes, puts the first of them that it still lists back where it was (`MailboxViewController.restore`).
nonisolated struct ListPlace: Equatable, Sendable {
    /// A row on screen, and how far its top is below the top of the list's view.
    struct Anchor: Equatable, Sendable {
        let row: ThreadSummary.ID
        let top: CGFloat

        /// Where the list scrolls to put this row, whose top is now at `y` in the list's content, back where it was:
        /// no further than `range`, the offsets the list can rest at.
        func offset(forRowAt y: CGFloat, within range: ClosedRange<CGFloat>) -> CGFloat {
            min(max(y - top, range.lowerBound), range.upperBound)
        }
    }

    /// The rows on screen, the one to keep in place first.
    private let anchors: [Anchor]

    /// The place among `rows`, those on screen, in a view that shows them from `top` down, under any bar above. The
    /// `picked` ones come first, since they are what the reader is on: the conversation being read, or the rows
    /// picked. The others follow from the top down, after them a row the top edge cuts: the reader is past it, and
    /// keeping it there would push the rows they are on down by whatever the new view lists between.
    init(onScreen rows: [Anchor], from top: CGFloat, picked: Set<ThreadSummary.ID>) {
        let rows = rows.sorted { $0.top < $1.top }
        let others = rows.filter { !picked.contains($0.row) }
        // Half a point, as rows rest between pixels.
        let cut = others.prefix { $0.top < top - 0.5 }
        anchors = rows.filter { picked.contains($0.row) } + others.dropFirst(cut.count) + cut.reversed()
    }

    /// The row to put back where it was: the first of them that `isListed` now, or `nil` when none is.
    func anchor(where isListed: (ThreadSummary.ID) -> Bool) -> Anchor? {
        anchors.first { isListed($0.row) }
    }
}
