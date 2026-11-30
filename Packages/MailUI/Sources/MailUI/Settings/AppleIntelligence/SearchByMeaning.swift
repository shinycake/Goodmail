import Foundation
import MailSense

/// Whether search also shows mail that means what was typed (`RelatedSearch`), below the mail holding its words. On
/// by default; it needs Apple Intelligence in Goodmail on too.
public enum SearchByMeaning {
    nonisolated public static var isOn: Bool {
        SenseChoices.isOn && UserDefaults.standard.object(forKey: isOnKey) as? Bool ?? true
    }

    nonisolated public static let isOnKey = "appleIntelligence.searchByMeaning"
}
