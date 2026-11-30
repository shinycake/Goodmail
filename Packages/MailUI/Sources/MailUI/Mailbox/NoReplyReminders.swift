public import MailCore

/// The conversations the reader wrote last in, asking something nobody answered in time (`ReplyWatch`). They lead
/// the Inbox, in Goodmail only, until someone answers, the reader writes again, or the reader dismisses them.
public struct NoReplyReminders {
    /// Each change to the conversations due, newest first.
    let threads: () -> AsyncThrowingStream<[ThreadSummary], any Error>
    /// Takes the reminders off the conversations; the store's change takes them out of the list.
    let dismiss: ([ThreadSummary.ID]) -> Void

    public init(
        threads: @escaping () -> AsyncThrowingStream<[ThreadSummary], any Error>,
        dismiss: @escaping ([ThreadSummary.ID]) -> Void
    ) {
        self.threads = threads
        self.dismiss = dismiss
    }
}

extension MailboxViewModel {
    /// Whether the thread is in the list for a reminder that nobody answered it.
    func awaitsReply(_ thread: ThreadSummary.ID) -> Bool {
        unanswered.contains { $0.id == thread }
    }

    /// Takes the no-reply reminders off the threads.
    func dismissReminders(_ threads: [ThreadSummary.ID]) {
        noReply?.dismiss(threads)
    }

    /// Ends the reminders of the threads the reader just put out of the way, so a reminded one doesn't stay at the
    /// top of the Inbox after Archive or Snooze.
    func endReminders(of threads: [ThreadSummary.ID]) {
        let reminded = threads.filter(awaitsReply)
        if !reminded.isEmpty { dismissReminders(reminded) }
    }
}
