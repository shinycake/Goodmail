import Foundation
import MailCore
import MailSense
import MailStore
import MailUI
import OSLog
import UIKit

/// Inbox suggestions (ADR-058): the Inbox's conversations are read by rules and, where Apple's model may, by the model,
/// in the background after each sync and prefetch, and only while the app is in the foreground. Leaving it suspends
/// the reading (`cancelPrefetch()`), and the next rounds of sync resume it.
extension AppModel {
    nonisolated static let suggestionLog = Logger(subsystem: "com.idanbirman.goodmail", category: "suggestions")

    /// The background reading, on Apple's model or, in a debug build launched with `-GoodmailCannedTriage YES`, on
    /// canned readings, since the Simulator may have no model: for UI tests and screenshots.
    static func makeTriage(database: OffMainDatabase, engine: SenseEngine) -> TriageMaker {
        var reader: any TriageReader = ModelTriageReader(engine: engine)
        #if DEBUG
            if UserDefaults.standard.bool(forKey: "GoodmailCannedTriage") { reader = CannedTriageReader() }
        #endif
        // Each write checks the choice again: it runs in order with the one that forgets everything when the
        // suggestions are turned off, so nothing read before is kept after.
        return TriageMaker(
            reader: reader, use: { InboxSuggestionChoice.use },
            store: TriageMaker.Store(
                candidates: { limit in try await database.offMain { try $0.triageCandidates(limit: limit) } },
                recordRuled: { ruled in
                    try await database.offMain { database in
                        guard InboxSuggestionChoice.use != .off else { return }
                        try database.recordTriage(ruled)
                    }
                },
                pending: { limit in try await database.offMain { try $0.pendingTriage(limit: limit) } },
                recordRead: { read in
                    try await database.offMain { database in
                        guard InboxSuggestionChoice.use == .withModel else { return }
                        try database.recordTriageReadings(read)
                    }
                }))
    }

    /// Forgets what the suggestions kept as soon as the reader turns them off, and what Apple's model said as soon as
    /// Apple Intelligence in Goodmail goes off, and reads again when either comes back on. Runs until the calling task
    /// is cancelled.
    func forgetSuggestionsWhenTurnedOff() async {
        var was = InboxSuggestionChoice.use
        // Turned off while this wasn't watching, as in an earlier launch whose forgetting didn't finish.
        await forget(from: .withModel, to: was)
        for await _ in NotificationCenter.default.notifications(named: UserDefaults.didChangeNotification) {
            let use = InboxSuggestionChoice.use
            defer { was = use }
            guard use != was else { continue }
            await forget(from: was, to: use)
        }
    }

    /// Forgets what going from `was` to `use` leaves unwanted, and starts reading for what it newly allows.
    private func forget(from was: TriageMaker.Use, to use: TriageMaker.Use) async {
        do {
            switch use {
            case .off:
                await triage.stop()
                try await database.offMain { try $0.forgetInboxSuggestions() }
            case .rulesOnly:
                await triage.stop()
                try await database.offMain { try $0.forgetTriageReadings() }
                await triage.start()
            case .withModel:
                if was != .withModel { await triage.start() }
            }
        } catch {
            Self.suggestionLog.error("Couldn't forget the Inbox suggestions: \(error, privacy: .private)")
        }
    }

    /// What the Inbox `mailbox` offers, and how it puts conversations aside.
    func inboxSuggestions(in mailbox: Mailbox) -> InboxSuggestionsFeed {
        let database = database
        return InboxSuggestionsFeed(
            suggestions: { database.inboxSuggestions(in: mailbox) { .now } },
            putAside: { [errands] threads in
                errands.start {
                    do {
                        try await database.offMain { try $0.dismissSuggestions(threads, now: .now) }
                    } catch {
                        Self.suggestionLog.error("Couldn't put a suggestion aside: \(error, privacy: .private)")
                    }
                }
            },
            unsubscribe: { [errands, listUnsubscriber] threads in
                errands.start { await Self.unsubscribe(from: threads, database: database, with: listUnsubscriber) }
            })
    }

    /// Leaves the mailing list of the newest of `threads` that names one, as its banner would, and remembers it left
    /// so the banner says so. A list that wants its page opens it, for the reader to finish there.
    private static func unsubscribe(
        from threads: [ThreadSummary], database: OffMainDatabase, with unsubscriber: ListUnsubscriber
    ) async {
        do {
            let found = try await database.offMain { database -> Message? in
                for thread in threads.sorted(by: { $0.date > $1.date }) {
                    if let message = try database.cachedMessages(inThread: thread.id).last(where: {
                        $0.unsubscribe != nil
                    }) {
                        return message
                    }
                }
                return nil
            }
            guard let message = found, let unsubscribe = message.unsubscribe else { return }
            switch try await unsubscriber.unsubscribe(unsubscribe, account: message.id.accountID) {
            case .done: UnsubscribedLists().insert(message.from.address, account: message.id.accountID)
            case .openPage(let url): await UIApplication.shared.open(url)
            }
        } catch {
            suggestionLog.error("Couldn't unsubscribe from a suggestion: \(error, privacy: .private)")
        }
    }
}

#if DEBUG
    extension AppModel {
        /// A synthetic mailbox never syncs, so nothing would start the reading: launched with canned readings, it
        /// starts at launch. `start()` only sets the maker's own run going, which the maker owns, so nothing waits here.
        func startCannedTriageInSyntheticMailbox() {
            guard SyntheticMailbox.requestedCount != nil, UserDefaults.standard.bool(forKey: "GoodmailCannedTriage")
            else { return }
            Task { [triage] in await triage.start() }
        }
    }

    /// Reads an email's kind from words in its subject, as the model would, for the Simulator.
    nonisolated private struct CannedTriageReader: TriageReader {
        func triage(of message: Message) async -> Triage.Outcome {
            let subject = message.subject.lowercased()
            if subject.contains("delivered") { return .answered(.shipping, .finished) }
            if subject.contains("receipt") || subject.contains("order") { return .answered(.receipt, .informational) }
            if subject.contains("sale") || subject.contains("% off") { return .answered(.promotion, .informational) }
            if message.unsubscribe != nil { return .answered(.newsletter, .informational) }
            return .answered(.personal, .needsReader)
        }
    }
#endif
