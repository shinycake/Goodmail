import MailCore
import UIKit

/// Keeping the reader's place while the list shows another view of the same rows, as a filter makes (`ListPlace`).
extension MailboxViewController {
    /// Makes `change`, which shows another view of the same rows, and puts the reader back where they were: the row
    /// they were on, or the topmost row on screen that is still listed, sits where it was. The list goes to its top
    /// when the new view lists none of the rows on screen.
    func keepingPlace(_ change: () -> Void) {
        let place = place()
        change()
        showRows(animated: false)
        // A list that holds still while rows leave catches up later, when no row can be put back any more, so it
        // goes to its top, as it did before a filter kept the place.
        guard case .free = listMotion else { return scrollToTop() }
        restore(place)
    }

    /// The reader's place now: the rows on screen, with those picked or read first.
    private func place() -> ListPlace {
        let shown = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
        let rows = collectionView.indexPathsForVisibleItems.compactMap { indexPath -> ListPlace.Anchor? in
            guard let id = dataSource.itemIdentifier(for: indexPath),
                let frame = collectionView.layoutAttributesForItem(at: indexPath)?.frame, frame.intersects(shown)
            else { return nil }
            return ListPlace.Anchor(row: id, top: frame.minY - collectionView.contentOffset.y)
        }
        return ListPlace(
            onScreen: rows, from: shown.minY - collectionView.contentOffset.y, picked: viewModel.selection.ids)
    }

    /// Scrolls so the first row of `place` that is still listed sits where it was, or to the top when none is.
    private func restore(_ place: ListPlace) {
        guard let anchor = place.anchor(where: { dataSource.indexPath(for: $0) != nil }) else { return scrollToTop() }
        // A row takes its real height only once it is on screen, so putting the anchor back moves it again as the
        // rows that came on screen above it are measured. It settles in two or three passes; the count only bounds
        // them.
        for _ in 0..<5 {
            collectionView.layoutIfNeeded()
            guard let indexPath = dataSource.indexPath(for: anchor.row),
                let y = collectionView.layoutAttributesForItem(at: indexPath)?.frame.minY
            else { return }
            let offset = anchor.offset(forRowAt: y, within: collectionView.restingOffsets)
            guard abs(offset - collectionView.contentOffset.y) >= 0.5 else { return }
            collectionView.contentOffset.y = offset
        }
    }

    /// Scrolls to the first row.
    func scrollToTop() {
        collectionView.setContentOffset(
            CGPoint(x: 0, y: collectionView.restingOffsets.lowerBound), animated: false)
    }
}
