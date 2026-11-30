import Foundation

/// Whether a long conversation opens with a card on what came since the reader last read it. On by default; with
/// Apple Intelligence in Goodmail off, the card names who wrote instead of what they said.
public enum CatchUpChoice {
    nonisolated public static var isOn: Bool {
        UserDefaults.standard.object(forKey: isOnKey) as? Bool ?? true
    }

    nonisolated public static let isOnKey = "catchUp.on"
}
