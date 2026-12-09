import Foundation
public import MailCore
import MailSense

/// Smart snooze for the menus that snooze one conversation: the times its latest email suggests, from Apple's models
/// or the dates alone, read once and shared by the reader that prewarms it and the menus that show it.
public struct SmartSnooze: Sendable {
    private let advisor: SmartSnoozeAdvisor
    /// What the menus' waits are measured on: the real time, or a clock a test moves.
    nonisolated let clock: any Clock<Duration>

    public init(advisor: SmartSnoozeAdvisor, clock: any Clock<Duration> = ContinuousClock()) {
        self.advisor = advisor
        self.clock = clock
    }

    /// Whether the person wants suggested times. With Apple Intelligence in Goodmail off, the dates are still read,
    /// without a model: the model chooses among them and names them, but never makes the times.
    nonisolated static var isOn: Bool {
        UserDefaults.standard.object(forKey: isOnKey) as? Bool ?? true
    }

    nonisolated static let isOnKey = "smartSnooze.on"

    /// The reading of `email` by the models `reach` allows, `nil` when Smart Snooze is off or the caller was
    /// cancelled.
    func reading(for email: SnoozeContext, reach: SnoozeReach) async -> SnoozeReading? {
        guard Self.isOn else { return nil }
        return await advisor.reading(for: email, reach: reach)
    }

    /// The reading for a menu someone opened: the model's when it comes within `limit`, else the email's dates alone,
    /// since an on-device model busy with other mail (list previews after a sync) can take longer than anyone waits.
    /// `nil` when Smart Snooze is off or the caller was cancelled.
    func menuReading(for email: SnoozeContext, within limit: Duration) async -> SnoozeReading? {
        guard Self.isOn else { return nil }
        let advisor = advisor
        switch await Deadline.run(within: limit, on: clock, { await advisor.reading(for: email, reach: .anyModel) }) {
        case .some(.some(let reading)): return reading
        case .some(.none): return nil
        case .none:
            if Task.isCancelled { return nil }
            return await advisor.detectedReading(for: email)
        }
    }

    /// The reading of `email` if one is ready, for a menu that shows it at once instead of its spinner.
    func keptReading(for email: SnoozeContext) -> SnoozeReading? {
        guard Self.isOn else { return nil }
        return advisor.keptReading(for: email.key)
    }

    /// The suggested times for `reading` now, beside the usual times the menus offer.
    static func choices(for reading: SnoozeReading, at now: Date = .now) -> [SmartSnoozeChoice] {
        SmartSnoozeRules.choices(
            from: reading, avoiding: LaterTime.snoozeChoices(at: now).map(\.date), at: now)
    }
}

/// One conversation's smart snooze, worked out when a menu opens.
struct SmartSnoozeOffer {
    /// Where the reading comes from.
    enum Source {
        /// An open conversation's: the messages it shows, read as the menu opens, since they may still be on their
        /// way when the menu is made.
        case shown(SmartSnooze, email: () -> SnoozeContext?)
        /// A list row's, which holds only a summary: loads the conversation and reads it, all within the time given.
        case row(@Sendable (Duration) async -> SnoozeReading?)
    }

    /// What a menu does as it opens.
    enum Opening {
        /// Shows this at once, without a spinner: a reading already kept, or `nil` when there is nothing to read.
        case ready(SnoozeReading?)
        /// Waits for the reading, at most the time given.
        case reading(@Sendable (Duration) async -> SnoozeReading?)
    }

    let source: Source

    func open() -> Opening {
        switch source {
        case .shown(let snooze, let email):
            guard let email = email() else { return .ready(nil) }
            if let kept = snooze.keptReading(for: email) { return .ready(kept) }
            return .reading { limit in await snooze.menuReading(for: email, within: limit) }
        case .row(let read):
            return .reading(read)
        }
    }
}
