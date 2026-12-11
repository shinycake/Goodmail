import MailCore
import SwiftUI
import UIKit

/// The Inbox's batch suggestion: a row above every section, outside the list's rows, which are conversations
/// (ADR-058). It shows while the view model's shelf offers one, and opens the review sheet.
extension MailboxViewController {
    /// The element kind of the row, a header of the whole list.
    static let suggestionKind = "inbox-suggestion"

    /// The list's row for the suggestion, which follows the view model on its own once made.
    func suggestionRegistration() -> UICollectionView.SupplementaryRegistration<UICollectionViewListCell> {
        UICollectionView.SupplementaryRegistration(elementKind: Self.suggestionKind) { [weak self] cell, _, _ in
            guard let self else { return }
            let model = viewModel
            cell.contentConfiguration = UIHostingConfiguration {
                SuggestionRow(model: model) { [weak self] in self?.review($0) }
            }
            .margins(.horizontal, 16)
            .margins(.vertical, 8)
            cell.backgroundConfiguration = .clear()
        }
    }

    /// The list's layout: one list section per section, and the suggestion's row above them while the shelf offers
    /// one.
    func makeLayout(_ list: UICollectionLayoutListConfiguration) -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { _, environment in
            NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment)
        }
    }

    /// Adds the suggestion's row above the list, or takes it away, as the shelf says. The layout is the one place
    /// that says whether it shows.
    func showSuggestionShelf() {
        guard let layout = collectionView.collectionViewLayout as? UICollectionViewCompositionalLayout else { return }
        let shows = viewModel.shelf != .hidden
        guard shows == layout.configuration.boundarySupplementaryItems.isEmpty else { return }
        let configuration = layout.configuration
        configuration.boundarySupplementaryItems =
            shows
            ? [
                NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: NSCollectionLayoutSize(
                        widthDimension: .fractionalWidth(1), heightDimension: .estimated(72)),
                    elementKind: Self.suggestionKind, alignment: .top)
            ] : []
        layout.configuration = configuration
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
        if picksWithPointer || traitCollection.horizontalSizeClass == .regular {
            // A Mac's page sheet ignores its preferred size, so the review is a form sheet there and on an iPad.
            review.modalPresentationStyle = .formSheet
        } else {
            review.modalPresentationStyle = .pageSheet
            review.sheetPresentationController?.detents = [.medium(), .large()]
            review.sheetPresentationController?.prefersGrabberVisible = true
        }
        present(review, animated: true)
    }
}
