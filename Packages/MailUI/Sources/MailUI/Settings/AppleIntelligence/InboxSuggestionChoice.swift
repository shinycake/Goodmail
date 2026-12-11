import Foundation
public import MailCore
import MailSense

/// Whether the Inbox offers batch suggestions on mail the reader is done with (ADR-058). On by default. With Apple
/// Intelligence in Goodmail off, the rules alone choose them.
public enum InboxSuggestionChoice {
    nonisolated public static var isOn: Bool {
        UserDefaults.standard.object(forKey: isOnKey) as? Bool ?? true
    }

    /// What the background reading may do now.
    nonisolated public static var use: TriageMaker.Use {
        guard isOn else { return .off }
        return SenseChoices.isOn ? .withModel : .rulesOnly
    }

    nonisolated public static let isOnKey = "appleIntelligence.inboxSuggestions"
}
