import Foundation

/// How long a sent question waits for an answer before it comes back to the top of the Inbox, or `off`. Kept on
/// this device, which is the one that watches what it sends.
nonisolated public enum ReplyReminderChoices {
    /// The days the reader can pick; 0 is off.
    static let dayChoices = [0, 2, 3, 5, 7]
    static let daysKey = "replyReminders.days"
    static let defaultDays = 3

    /// The wait the reader picked, or `nil` when reminders are off.
    public static var wait: Duration? {
        let days = UserDefaults.standard.object(forKey: daysKey) as? Int ?? defaultDays
        return days > 0 ? .seconds(days * 24 * 3600) : nil
    }
}
