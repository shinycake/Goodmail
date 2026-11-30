import Foundation
import MailCore

extension ThreadViewModel {
    /// The conversation's smart snooze for its Snooze menus, while it can be snoozed.
    var smartSnoozeOffer: SmartSnoozeOffer? {
        guard let smartSnooze, isSnoozable else { return nil }
        return SmartSnoozeOffer(snooze: smartSnooze) { [weak self] in
            guard let self else { return nil }
            return snoozeEmail(in: messages)
        }
    }

    /// The first time the email suggests, when its reading is ready, for the snooze picker to start at.
    var firstSuggestedSnooze: Date? {
        guard let smartSnooze, let email = snoozeEmail(in: messages),
            let reading = smartSnooze.keptReading(for: email)
        else { return nil }
        return SmartSnooze.choices(for: reading).first?.date
    }

    /// What smart snooze reads of `messages`, while the conversation can be snoozed.
    func snoozeEmail(in messages: [Message]) -> SnoozeContext? {
        guard smartSnooze != nil, isSnoozable else { return nil }
        return SnoozeContext(thread: thread.id, messages: messages)
    }

    /// Reads each newest email for smart snooze ahead of its menu, on the device alone, so opening a conversation
    /// never spends the person's Private Cloud Compute requests. A newer email stops the reading of the one before,
    /// and leaving the conversation ends the stream and stops the last; the advisor goes on with a reading a menu
    /// still waits for.
    func prewarmSnooze(_ emails: AsyncStream<SnoozeContext>) async {
        guard let smartSnooze else { return }
        // This loop owns each reading's task: it cancels it when a newer email replaces it, and cancels and awaits
        // the last before it returns, so none outlives the observation that called it.
        var reading: Task<Void, Never>?
        for await email in emails {
            reading?.cancel()
            reading = Task { @concurrent in _ = await smartSnooze.reading(for: email, reach: .onDevice) }
        }
        reading?.cancel()
        await reading?.value
    }

    /// Snoozing takes a conversation out of the Inbox for a while; one in Spam or Trash isn't kept that way.
    private var isSnoozable: Bool {
        let place = ThreadPlace(thread, in: mailbox)
        return place != .spam && place != .trash
    }
}
