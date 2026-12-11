import MailCore
import SwiftUI
import UIKit

/// The Inbox's batch suggestion: a row above every section, outside the list's rows, which are conversations
/// (ADR-058). It shows while the view model's shelf offers one, and opens the review sheet.
extension MailboxViewController {
    /// The element kind of the row, a header of the whole list.
    static let suggestionKind = "inbox-suggestion"

    /// The list's row for the suggestion: the one `shownShelf` holds.
    func suggestionRegistration() -> UICollectionView.SupplementaryRegistration<UICollectionViewListCell> {
        UICollectionView.SupplementaryRegistration(elementKind: Self.suggestionKind) { [weak self] cell, _, _ in
            self?.showSuggestion(in: cell)
        }
    }

    private func showSuggestion(in cell: UICollectionViewListCell) {
        let model = viewModel
        cell.contentConfiguration = UIHostingConfiguration {
            SuggestionRow(
                shelf: shownShelf, review: { [weak self] in self?.review($0) }, notNow: { model.notNow($0) })
        }
        .margins(.horizontal, 16)
        .margins(.vertical, 8)
        cell.backgroundConfiguration = .clear()
    }

    /// The list's layout: one list section per section, and the suggestion's row above them while the shelf offers
    /// one.
    func makeLayout(_ list: UICollectionLayoutListConfiguration) -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { _, environment in
            NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment)
        }
    }

    /// Shows what the view model's shelf offers above the list, while the list takes changes as they come: the row
    /// comes or goes in the layout, or the one shown takes the new suggestion. A reader scrolled down the list stays
    /// on the rows they were reading.
    func showSuggestionShelf() {
        guard case .free = listMotion,
            let layout = collectionView.collectionViewLayout as? UICollectionViewCompositionalLayout
        else { return }
        let shelf = viewModel.shelf
        guard shelf != shownShelf else { return }
        let showed = shownShelf != .hidden
        shownShelf = shelf
        guard (shelf != .hidden) != showed else { return reshowSuggestion(in: layout) }
        func height() -> CGFloat {
            collectionView.layoutIfNeeded()
            guard !layout.configuration.boundarySupplementaryItems.isEmpty else { return 0 }
            return layout.layoutAttributesForSupplementaryView(
                ofKind: Self.suggestionKind, at: IndexPath(item: 0, section: 0))?.frame.height ?? 0
        }
        let before = height()
        let atTop = collectionView.contentOffset.y <= collectionView.restingOffsets.lowerBound + 0.5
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
        // At the top the row shows or the list closes over it; further down the rows on screen stay where they are.
        guard !atTop else { return }
        let offset = collectionView.contentOffset.y + height() - before
        collectionView.contentOffset.y = min(
            max(offset, collectionView.restingOffsets.lowerBound), collectionView.restingOffsets.upperBound)
    }

    /// Gives the row on screen the suggestion now shown, and lets it take its new height.
    private func reshowSuggestion(in layout: UICollectionViewCompositionalLayout) {
        let index = IndexPath(item: 0, section: 0)
        guard
            let cell = collectionView.supplementaryView(forElementKind: Self.suggestionKind, at: index)
                as? UICollectionViewListCell
        else { return }
        showSuggestion(in: cell)
        let context = UICollectionViewLayoutInvalidationContext()
        context.invalidateSupplementaryElements(ofKind: Self.suggestionKind, at: [index])
        layout.invalidateLayout(with: context)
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
        // A form sheet: a Mac's page sheet ignores its preferred size, and on an iPhone it's a sheet with detents.
        review.modalPresentationStyle = .formSheet
        if let presentation = review.sheetPresentationController {
            presentation.detents = [.medium(), .large()]
            presentation.prefersGrabberVisible = true
        }
        present(review, animated: true)
    }
}
