#if DEBUG
    import Foundation
    import MailCore
    import MailStore

    /// Launch with `-GoodmailSyntheticCorpus <repo>/TestMail` beside `-GoodmailSyntheticThreads` to file the test-mail
    /// corpus into the synthetic mailbox as whole threads, messages and bodies included, so the reader and compose
    /// can be checked in the simulator without signing in. Each corpus folder is one thread at the top of the first
    /// account's Inbox. Attachments list but don't open: their data would come from a provider. A message with the
    /// header `X-Goodmail-Unread: yes` is filed unread, and so is its thread. A thread whose first message has
    /// `X-Goodmail-Days-Ago: N` is filed that many days back, and unread only as its messages say.
    nonisolated enum SyntheticCorpus {
        static var requestedFolder: URL? {
            UserDefaults.standard.string(forKey: "GoodmailSyntheticCorpus").map { URL(filePath: $0) }
        }

        static func file(_ corpus: URL, into database: MailDatabase, account: AccountID, now: Date = .now) throws {
            let folders = try FileManager.default.contentsOfDirectory(at: corpus, includingPropertiesForKeys: nil)
                .filter(\.hasDirectoryPath)
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            for (index, folder) in folders.enumerated() {
                let thread = ThreadSummary.ID(accountID: account, threadID: "corpus-\(folder.lastPathComponent)")
                let raws = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                    .filter { $0.pathExtension == "eml" }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                    .map { try Data(contentsOf: $0) }
                guard let first = raws.first else { continue }
                let daysAgo = MIMEPart(parsing: first).header("X-Goodmail-Days-Ago").flatMap(Double.init)
                // Moved as a whole to just before launch, or to the days back it asks, keeping the gaps between its
                // messages.
                let latest = now.addingTimeInterval(-Double(index) * 300 - (daysAgo ?? 0) * 24 * 3600)
                let messages = shifted(raws.enumerated().map { message($1, number: $0, in: thread) }, endingAt: latest)
                guard let last = messages.last else { continue }
                try database.upsert([
                    ThreadSummary(
                        id: thread, subject: messages[0].subject, snippet: last.snippet, sender: last.from,
                        date: last.date,
                        isUnread: (daysAgo == nil && index.isMultiple(of: 2)) || messages.contains(where: \.isUnread),
                        messageCount: messages.count,
                        labelIDs: ["INBOX", "CATEGORY_PERSONAL"])
                ])
                try database.save(messages, inThread: thread)
            }
        }

        private static func message(_ raw: Data, number: Int, in thread: ThreadSummary.ID) -> Message {
            let mime = MIMEPart(parsing: raw)
            let plain = mime.content().body.plain ?? ""
            var message = Message(
                id: Message.ID(accountID: thread.accountID, messageID: "\(thread.threadID)-\(number)"),
                threadID: thread.threadID,
                mime: mime,
                date: mime.header("Date").flatMap(dateFormatter.date(from:)) ?? .distantPast,
                snippet: String(plain.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(200)),
                labelIDs: ["INBOX"])
            // The corpus writes as its tester, which stands in for this account: its messages are the ones sent.
            if message.from.address == "tester@example.com" { message.labelIDs = [SystemLabel.sent] }
            if mime.header("X-Goodmail-Unread") == "yes" { message.labelIDs.insert("UNREAD") }
            return message
        }

        private static func shifted(_ messages: [Message], endingAt latest: Date) -> [Message] {
            guard let newest = messages.map(\.date).max() else { return messages }
            let offset = latest.timeIntervalSince(newest)
            return messages.map { message in
                var message = message
                message.date = message.date == .distantPast ? latest : message.date.addingTimeInterval(offset)
                return message
            }
        }

        private static let dateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
            return formatter
        }()
    }
#endif
