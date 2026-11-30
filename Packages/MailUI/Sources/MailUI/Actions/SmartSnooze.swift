import Foundation
public import MailCore
import MailSense

/// Smart snooze for the menus that snooze one conversation: the times its latest email suggests, from Apple's models
/// or the dates alone, read once and shared by the reader that prewarms it and the menus that show it.
public struct SmartSnooze: Sendable {
    private let advisor: SmartSnoozeAdvisor

    public init(advisor: SmartSnoozeAdvisor) {
        self.advisor = advisor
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
        switch await Deadline.run(within: limit, { await advisor.reading(for: email, reach: .anyModel) }) {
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

/// One conversation's smart snooze: what to read, worked out when a menu opens, since its messages may still be on
/// their way when the menu is made.
struct SmartSnoozeOffer {
    let snooze: SmartSnooze
    let email: () -> SnoozeContext?
}
