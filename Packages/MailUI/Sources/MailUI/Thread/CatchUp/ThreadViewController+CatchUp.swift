import MailCore
import UIKit

extension ThreadViewController {
    /// The conversation's views with the catch-up card, while it shows, above the first new message's card, row or
    /// run of bubbles, which starts with it (`ChatTranscript`'s `breakingBefore`).
    func placingCatchUp(_ views: [UIView]) -> [UIView] {
        guard let new = viewModel.catchUp.newMessages else { return views }
        catchUpCard.configure(viewModel.catchUp)
        let anchor: UIView? =
            switch viewModel.layout {
            case .classic: cards[new.first] ?? rows[new.first]
            case .chat: runs.values.first { $0.view(for: new.first) != nil }
            }
        guard let anchor, var index = views.firstIndex(of: anchor) else { return views }
        // Above the run's time too, which belongs to the new messages.
        if index > 0, views[index - 1] is ChatTimestampView { index -= 1 }
        var placed = views
        placed.insert(catchUpCard, at: index)
        return placed
    }

    /// Closes the card, and moves VoiceOver to the first new message it sat above.
    func closeCatchUp() {
        let views = stack.arrangedSubviews
        let first = views.firstIndex(of: catchUpCard).map { $0 + 1 }.flatMap {
            views.indices.contains($0) ? views[$0] : nil
        }
        viewModel.dismissCatchUp()
        SystemAccessibility.post(.layoutChanged, argument: first)
    }

    /// Scrolls the catch-up card to the top when it shows, so the reader sees it before the messages it's about. A
    /// card already in full view from the top, as in a short conversation, leaves the conversation at its top, so the
    /// subject stays in view rather than sliding under the bar.
    func scrollToCatchUp() -> Bool {
        guard catchUpCard.isDescendant(of: scrollView) else { return false }
        view.layoutIfNeeded()
        let inset = scrollView.adjustedContentInset
        let shownFromTheTop = scrollView.bounds.height - inset.top - inset.bottom
        if catchUpCard.convert(catchUpCard.bounds, to: scrollView).maxY > shownFromTheTop {
            scrollToTop(of: catchUpCard, animated: false)
        }
        return true
    }
}
