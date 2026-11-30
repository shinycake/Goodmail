#if DEBUG
    import Foundation
    import MailCore
    import MailStore

    /// With `-GoodmailSyntheticUnanswered YES` beside `-GoodmailSyntheticThreads`, two questions the reader sent four
    /// and five days ago, in Sent alone, that nobody answered, so the Inbox leads with No reply yet.
    nonisolated enum SyntheticReplies {
        static func seedIfRequested(in database: MailDatabase, account: AccountID, now: Date) throws {
            guard UserDefaults.standard.bool(forKey: "GoodmailSyntheticUnanswered") else { return }
            let asked = [
                ("Can you send the signed lease by Friday?", "Hi Noa, can you send the signed lease by Friday?"),
                ("Dinner on the 12th?", "Are you free for dinner on the 12th? Thinking of trying the new place."),
            ]
            let threads = asked.enumerated().map { index, question in
                ThreadSummary(
                    id: ThreadSummary.ID(accountID: account, threadID: "asked\(index)"), subject: question.0,
                    snippet: question.1, sender: Contact(name: "You", address: "you@example.com"),
                    date: now.addingTimeInterval(-Double(4 + index) * 86_400), isUnread: false, messageCount: 1,
                    labelIDs: [SystemLabel.sent])
            }
            try database.upsert(threads)
            try database.setReplyWatches(
                Dictionary(
                    uniqueKeysWithValues: threads.map {
                        ($0.id, ReplyWatch(thread: $0.id, sentAt: $0.date, state: .due) as ReplyWatch?)
                    }))
        }
    }
#endif
