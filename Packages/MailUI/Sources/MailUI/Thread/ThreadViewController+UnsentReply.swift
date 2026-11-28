import UIKit

/// A chat reply typed and not sent is never lost: it goes to Drafts as the reader goes, and as the app leaves the
/// screen, where iOS may end it without the reader ever being let go.
extension ThreadViewController {
    /// A chat reply typed and never sent goes to Drafts rather than away with the reader, and the field is emptied.
    func keepUnsentReply() {
        viewModel.leaveChatReply(composer.takeUnsent())
    }

    /// Leaving the app keeps the reply with the provider, in case the app isn't opened again, as the composer keeps
    /// its message (`ComposeViewController.keepDraft`).
    func followScene() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(keepReplyInBackground(_:)), name: UIScene.didEnterBackgroundNotification,
            object: nil)
    }

    /// Only this reader's own scene going to the background keeps its reply, not another window's. The field stays as
    /// it is, with its caret and what is being attached: the reader may come back and go on typing, and what they
    /// send then takes the kept version's place.
    @objc private func keepReplyInBackground(_ notification: Notification) {
        guard let left = notification.object as? UIScene, left === scene else { return }
        viewModel.keepChatReply(composer.unsent)
    }
}
