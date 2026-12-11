import MailCore
import SwiftUI
import UIKit

/// The Inbox's batch suggestion: a row above every section, outside the list's rows, which are conversations
/// (ADR-058). It shows while the view model's shelf offers one, and opens the review sheet.
extension MailboxViewController {
    /// The element kind of the row, a header of the whole list.
    static let suggestionKind = "inbox-suggestion"

    /// The list's row for the suggestion, which follows `shownSuggestion` on its own once made. A plain cell, as a
    /// list cell in a header's place styles what it holds as a header.
    func suggestionRegistration() -> UICollectionView.SupplementaryRegistration<UICollectionViewCell> {
        UICollectionView.SupplementaryRegistration(elementKind: Self.suggestionKind) { [weak self] cell, _, _ in
            guard let self else { return }
            let model = viewModel
            cell.contentConfiguration = UIHostingConfiguration {
                SuggestionRow(
                    shown: shownSuggestion, review: { [weak self] in self?.review($0) },
                    notNow: { model.notNow($0) })
            }
            .margins(.horizontal, 16)
            .margins(.vertical, 8)
        }
    }

    /// The list's layout: one list section per section, and the suggestion's row above them while the shelf offers
    /// one.
    func makeLayout(_ list: UICollectionLayoutListConfiguration) -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { _, environment in
            NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment)
        }
    }

    /// Shows what the view model's shelf offers above the list, while the list takes changes as they come: the row
    /// comes or goes in the layout, or the one shown follows the new suggestion. A reader who sees the list's first
    /// row sees the suggestion come above it; one scrolled further down stays on the rows they were reading.
    func showSuggestionShelf() {
        guard case .free = listMotion,
            let layout = collectionView.collectionViewLayout as? UICollectionViewCompositionalLayout
        else { return }
        let shelf = viewModel.shelf
        guard shelf != shownSuggestion.shelf else { return }
        let showed = shownSuggestion.shelf != .hidden
        shownSuggestion.shelf = shelf
        guard (shelf != .hidden) != showed else {
            // The row follows on its own; its new words may take another height.
            let context = UICollectionViewLayoutInvalidationContext()
            context.invalidateSupplementaryElements(
                ofKind: Self.suggestionKind,
                at: collectionView.indexPathsForVisibleSupplementaryElements(ofKind: Self.suggestionKind))
            return layout.invalidateLayout(with: context)
        }
        func height() -> CGFloat {
            collectionView.layoutIfNeeded()
            guard !layout.configuration.boundarySupplementaryItems.isEmpty else { return 0 }
            return layout.layoutAttributesForSupplementaryView(
                ofKind: Self.suggestionKind, at: IndexPath(item: 0, section: 0))?.frame.height ?? 0
        }
        let before = height()
        let seesTheTop = seesFirstRow()
        let configuration = layout.configuration
        configuration.boundarySupplementaryItems =
            showed
            ? []
            : [
                NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: NSCollectionLayoutSize(
                        widthDimension: .fractionalWidth(1), heightDimension: .estimated(72)),
                    elementKind: Self.suggestionKind, alignment: .top)
            ]
        layout.configuration = configuration
        let after = height()
        guard !seesTheTop else { return scrollToTop() }
        let offset = collectionView.contentOffset.y + after - before
        let resting = collectionView.restingOffsets
        collectionView.contentOffset.y = min(max(offset, resting.lowerBound), resting.upperBound)
    }

    /// Whether the list's first row shows from its top: the reader is at the top of the list, even with the large
    /// title folded away.
    private func seesFirstRow() -> Bool {
        let first = IndexPath(item: 0, section: 0)
        guard collectionView.indexPathsForVisibleItems.contains(first),
            let frame = collectionView.layoutAttributesForItem(at: first)?.frame
        else { return false }
        return frame.minY >= collectionView.contentOffset.y + collectionView.adjustedContentInset.top - 0.5
    }

    /// Opens the conversations `suggestion` takes, to leave any out before it's done.
    private func review(_ suggestion: InboxSuggestion) {
        guard presentedViewController == nil else { return }
        let model = viewModel
        weak var sheet: UIViewController?
        let close: () -> Void = { sheet?.dismiss(animated: true) }
        let review = UIHostingController(
            rootView: SuggestionReview(
                suggestion: suggestion,
                act: { action, included in
                    close()
                    model.act(action, on: suggestion, including: included)
                },
                notNow: {
                    close()
                    model.notNow(suggestion)
                },
                close: close))
        sheet = review
        // A form sheet, as a Mac's page sheet ignores its preferred size.
        review.modalPresentationStyle = .formSheet
        // Tall enough for the conversations: at half height the buttons covered all but two.
        review.sheetPresentationController?.prefersGrabberVisible = true
        present(review, animated: true)
    }
}
