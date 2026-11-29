import MailCore
import UIKit

/// The view model's selection as the rows show it. The view model holds it (`ListSelection`): the pick in a desktop
/// window and in Select mode on touch, however many rows it has, and the open conversation's row while touch browses.
/// The collection view only shows it, on the rows on screen and on each row as it scrolls in. It is never told to
/// select a whole mailbox: selecting 50,000 rows one by one took it half a minute.
extension MailboxViewController {
    /// Shows the view model's selection on the rows on screen, changing only the rows whose state differs.
    func showPick() {
        guard isViewLoaded else { return }
        let picked = viewModel.selection.ids
        let selected = collectionView.indexPathsForSelectedItems ?? []
        let visible = collectionView.indexPathsForVisibleItems
        let stale = selected.filter { !(dataSource.itemIdentifier(for: $0).map(picked.contains) ?? false) }
        var showing = Set(selected)
        // Clearing every row at once, and picking those on screen again, beats deselecting thousands one by one.
        if stale.count > visible.count {
            clearSelection()
            showing = []
        } else {
            // The row of a conversation the reader left fades as touch browses. A pick changes at once.
            let fades = !picksWithPointer && !isEditing
            for indexPath in stale { collectionView.deselectItem(at: indexPath, animated: fades) }
        }
        for indexPath in visible where !showing.contains(indexPath) {
            guard let id = dataSource.itemIdentifier(for: indexPath), picked.contains(id) else { continue }
            collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
        }
    }

    /// Shows on a row, as it scrolls in, that the view model picks it or reads it, in every mode. The collection
    /// view doesn't count the cell among its rows on screen yet, so selecting the row leaves the cell as it was, and
    /// the cell is told too.
    func showPick(on cell: UICollectionViewCell, at indexPath: IndexPath) {
        guard !cell.isSelected, let id = dataSource.itemIdentifier(for: indexPath),
            viewModel.selection.ids.contains(id)
        else { return }
        collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
        cell.isSelected = true
    }

    /// Deselects every row at once. Deselecting rows one by one costs a layout pass over every section each, which
    /// takes seconds once thousands of rows are selected.
    func clearSelection() {
        collectionView.selectItem(at: nil, animated: false, scrollPosition: [])
    }
}
