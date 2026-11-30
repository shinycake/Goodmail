import Foundation
public import MailCore
import os

/// Smart snooze for a list's rows, which hold only summaries: the snooze, and how to load a conversation's messages
/// for it to read when someone snoozes from the row.
public nonisolated struct ListSmartSnooze: Sendable {
    /// How long a swipe's sheet waits for suggestions before it shows the usual times alone. A sheet has no spinner
    /// to fill in later, so it can't wait for a busy model the way a menu does.
    static let sheetWait: Duration = .seconds(1)
    /// How much of `sheetWait` goes to the model before the sheet settles for the email's dates alone.
    static let sheetModelWait: Duration = .milliseconds(500)

    private static let log = Logger(subsystem: "com.idanbirman.goodmail", category: "smart-snooze")

    let snooze: SmartSnooze
    private let messages: @Sendable (ThreadSummary.ID) async throws -> [Message]

    /// `messages` gives a conversation's messages, from the device when it has them all, else from the service.
    public init(
        snooze: SmartSnooze, messages: @escaping @Sendable (ThreadSummary.ID) async throws -> [Message]
    ) {
        self.snooze = snooze
        self.messages = messages
    }

    /// The Snooze menu's suggestions for `thread`, `nil` when the person turned Smart Snooze off.
    @MainActor func offer(for thread: ThreadSummary.ID) -> SmartSnoozeOffer? {
        guard SmartSnooze.isOn else { return nil }
        return SmartSnoozeOffer(snooze: snooze, email: .loaded { [self] in await email(of: thread) })
    }

    /// The reading for a swipe's sheet: what comes within `sheetWait`, `nil` when nothing does, Smart Snooze is off or
    /// the caller was cancelled.
    func sheetReading(for thread: ThreadSummary.ID) async -> SnoozeReading? {
        guard SmartSnooze.isOn else { return nil }
        let reading = await Deadline.run(within: Self.sheetWait) { [self] in
            guard let email = await email(of: thread) else { return nil as SnoozeReading? }
            return await snooze.menuReading(for: email, within: Self.sheetModelWait)
        }
        return reading ?? nil
    }

    /// What smart snooze reads of `thread`: its latest message. `nil` when it has none or they can't be loaded, and
    /// the menu then shows the usual times alone.
    @concurrent private func email(of thread: ThreadSummary.ID) async -> SnoozeContext? {
        do {
            return SnoozeContext(thread: thread, messages: try await messages(thread))
        } catch {
            Self.log.error("Couldn't load a conversation to suggest snooze times: \(error, privacy: .private)")
            return nil
        }
    }
}

extension MailboxViewModel {
    /// The suggested snooze times for `threads`, when they are one conversation and the list can load it.
    func smartSnoozeOffer(for threads: [ThreadSummary.ID]) -> SmartSnoozeOffer? {
        guard threads.count == 1, let thread = threads.first else { return nil }
        return smartSnooze?.offer(for: thread)
    }

    /// The suggested snooze times for a swipe's sheet on `thread`, as many as come in time.
    func sheetSnoozeReading(for thread: ThreadSummary.ID) async -> SnoozeReading? {
        await smartSnooze?.sheetReading(for: thread)
    }
}
