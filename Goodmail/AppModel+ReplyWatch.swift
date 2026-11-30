import Foundation
import MailCore
import MailStore
import MailUI
import OSLog

/// Reply reminders (`ReplyWatch`): a message the reader sends that asks for an answer is watched from the sync after
/// it goes, and each sync after that ends it once someone answers, or brings it due once the wait is over.
extension AppModel {
    nonisolated static let replyLog = Logger(subsystem: "com.idanbirman.goodmail", category: "replies")
    /// How far back a just-sent message's conversation may date, given the undo window and the sync after it.
    private static let sentLanded: TimeInterval = 15 * 60

    /// Watches each of `sent`, just synced, in the conversation it landed in, replacing what was watched there: the
    /// reader wrote again. One whose conversation isn't found yet isn't watched, and none is with reminders off.
    func watchForReplies(to sent: [Draft], from id: AccountID) async {
        guard let wait = ReplyReminderChoices.wait else { return }
        let own = ReplyWatch.ownAddresses(accounts)
        let since = Date.now.addingTimeInterval(-Self.sentLanded)
        do {
            try await database.offMain { database in
                let recent = try database.threads(of: id, since: since)
                var started: [ReplyWatch] = []
                var ended: [ThreadSummary.ID] = []
                for draft in sent {
                    guard let thread = ReplyWatch.thread(of: draft, among: recent, own: own) else { continue }
                    let expectation = ReplyExpectation(newWords: draft.body.text)
                    if let watch = ReplyWatch.started(
                        by: draft, in: thread.id, at: thread.date, expectation: expectation, own: own, wait: wait)
                    {
                        started.append(watch)
                    } else {
                        ended.append(thread.id)
                    }
                }
                try database.endReplyWatches(ended)
                try database.startReplyWatches(started)
            }
        } catch {
            Self.replyLog.error("Couldn't watch sent mail for replies: \(error, privacy: .private)")
        }
    }

    /// Brings the watches of the accounts just synced up to now, or ends them all with reminders off.
    func updateReplyWatches(in synced: [Account]) async {
        let isOn = ReplyReminderChoices.wait != nil
        let ids = Set(synced.map(\.id))
        do {
            try await database.offMain { database in
                if isOn {
                    try database.updateReplyWatches(in: ids, now: .now)
                } else {
                    try database.endAllReplyWatches()
                }
            }
        } catch {
            Self.replyLog.error("Couldn't check sent mail for replies: \(error, privacy: .private)")
        }
    }

    /// What the Inbox `mailbox` shows of the reply reminders, and how it dismisses them. With reminders off there
    /// are none to show once the next sync ends them.
    func noReplyReminders(in mailbox: Mailbox) -> NoReplyReminders {
        let database = database
        return NoReplyReminders(
            threads: { database.unansweredThreads(in: mailbox) },
            dismiss: { [errands] threads in
                errands.start {
                    do {
                        try await database.offMain { try $0.endReplyWatches(threads) }
                    } catch {
                        Self.replyLog.error("Couldn't dismiss a reply reminder: \(error, privacy: .private)")
                    }
                }
            })
    }
}
