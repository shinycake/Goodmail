import Foundation
import MailCore
import MailSense
import MailStore
import MailUI
import OSLog

/// List summaries (`Gist`): long newsletters and conversations get a line from Apple's model in place of their
/// snippet, made in the background after a sync and after prefetch stores new bodies, and only while the app is in the
/// foreground: leaving it suspends them (`cancelPrefetch()`), and the next rounds of sync resume them.
extension AppModel {
    nonisolated static let gistLog = Logger(subsystem: "com.idanbirman.goodmail", category: "gists")

    /// The background pass, on Apple's model or, in a debug build launched with `-GoodmailCannedGists YES`, on canned
    /// lines, since the Simulator may have no model: for UI tests and screenshots.
    static func makeGists(database: OffMainDatabase, engine: SenseEngine) -> GistMaker {
        var reader: any GistReader = ModelGistReader(engine: engine)
        #if DEBUG
            if UserDefaults.standard.bool(forKey: "GoodmailCannedGists") { reader = CannedGistReader() }
        #endif
        return GistMaker(
            reader: reader, isOn: { ListSummaries.isOn },
            candidates: { since, limit in
                try await database.offMain { try $0.gistCandidates(since: since, limit: limit) }
            },
            record: { read in
                // Checked in the write, which runs in order with the one that forgets them all when they're turned
                // off, so none read before is kept after.
                try await database.offMain { database in
                    guard ListSummaries.isOn else { return }
                    try database.recordGists(read)
                }
            })
    }

    /// Forgets every summary as soon as the reader turns them, or Apple Intelligence in Goodmail, off, so the list
    /// shows snippets at once, and starts again when they're turned back on. Runs until the calling task is cancelled.
    func forgetGistsWhenTurnedOff() async {
        var wasOn = ListSummaries.isOn
        // Turned off while this wasn't watching, as in an earlier launch whose forgetting didn't finish.
        if !wasOn { await forgetGists() }
        for await _ in NotificationCenter.default.notifications(named: UserDefaults.didChangeNotification) {
            let isOn = ListSummaries.isOn
            defer { wasOn = isOn }
            guard wasOn != isOn else { continue }
            guard !isOn else {
                await gists.start()
                continue
            }
            await gists.stop()
            await forgetGists()
        }
    }

    private func forgetGists() async {
        do {
            try await database.offMain { try $0.forgetGists() }
        } catch {
            Self.gistLog.error("Couldn't forget the list summaries: \(error, privacy: .private)")
        }
    }
}

#if DEBUG
    extension AppModel {
        /// A synthetic mailbox never syncs, so nothing would start the pass: launched with canned lines, it starts
        /// at launch. `start()` only sets the maker's own run going, which the maker owns, so nothing waits here.
        func startCannedGistsInSyntheticMailbox() {
            guard SyntheticMailbox.requestedCount != nil, UserDefaults.standard.bool(forKey: "GoodmailCannedGists")
            else { return }
            Task { [gists] in await gists.start() }
        }
    }

    /// A line for every long email, as a model writes one.
    nonisolated private struct CannedGistReader: GistReader {
        func gist(of message: Message) async -> Gist.Outcome {
            .line("Flight prices to Tokyo dropped; the sale ends Friday")
        }
    }
#endif
