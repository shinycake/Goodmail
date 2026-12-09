import Foundation
public import MailCore
import os

/// Smart snooze for a list's rows, which hold only summaries: the snooze, and how to load a conversation's messages
/// for it to read when someone snoozes from the row.
public nonisolated struct ListSmartSnooze: Sendable {
    /// How long a swipe's sheet waits for suggestions before it shows the usual times alone. A sheet has no spinner
    /// to fill in later, so it can't wait for a busy model the way a menu does.
    static let sheetWait: Duration = .seconds(1)
    /// The most of `sheetWait` the model gets before the sheet settles for the email's dates alone.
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
        return SmartSnoozeOffer(source: .row { [self] limit in await reading(of: thread, within: limit) })
    }

    /// The reading for a swipe's sheet, `nil` when none comes within `sheetWait`.
    func sheetReading(for thread: ThreadSummary.ID) async -> SnoozeReading? {
        guard SmartSnooze.isOn else { return nil }
        return await reading(of: thread, within: Self.sheetWait, modelWait: Self.sheetModelWait)
    }

    /// `thread`'s reading within `limit`: loading its messages takes what it needs of it, and the model gets the rest,
    /// at most `modelWait` when given, before the email's dates alone stand in. `nil` when its messages don't come in time or
    /// can't be loaded, Smart Snooze is off or the caller was cancelled.
    func reading(
        of thread: ThreadSummary.ID, within limit: Duration, modelWait: Duration? = nil
    ) async -> SnoozeReading? {
        guard let (loaded, left) = await snooze.clock.run(within: limit, { await email(of: thread) }),
            let email = loaded
        else { return nil }
        return await snooze.menuReading(for: email, within: modelWait.map { min(left, $0) } ?? left)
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

    /// The suggested snooze times for a swipe's sheet on `thread`, if they come in time.
    func sheetSnoozeReading(for thread: ThreadSummary.ID) async -> SnoozeReading? {
        await smartSnooze?.sheetReading(for: thread)
    }
}

extension Clock where Duration == Swift.Duration {
    /// `work`'s result within `limit` on this clock, and what is left of the limit once it ends; `nil` as
    /// `Deadline.run` gives it. A member, so a caller holding `any Clock` has it opened to compare its instants.
    fileprivate nonisolated func run<Value: Sendable>(
        within limit: Duration, _ work: @escaping @Sendable () async -> Value
    ) async -> (value: Value, left: Duration)? {
        let end = now.advanced(by: limit)
        guard let value = await Deadline.run(within: limit, on: self, work) else { return nil }
        return (value, max(now.duration(to: end), .zero))
    }
}
