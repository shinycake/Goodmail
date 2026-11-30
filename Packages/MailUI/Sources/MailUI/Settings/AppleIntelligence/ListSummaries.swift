import Foundation
import MailSense

/// Whether long newsletters and conversations get a one-line summary in the list (`Gist`). On by default; it needs
/// Apple Intelligence in Goodmail on too.
public enum ListSummaries {
    nonisolated public static var isOn: Bool {
        SenseChoices.isOn && UserDefaults.standard.object(forKey: isOnKey) as? Bool ?? true
    }

    nonisolated public static let isOnKey = "appleIntelligence.summaries"
}
