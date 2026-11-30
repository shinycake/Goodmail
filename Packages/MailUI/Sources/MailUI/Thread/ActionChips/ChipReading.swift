import Foundation
import MailCore

/// What a conversation's chips are worked out from (`ActionChips.chips`), each part kept up to date on its own: what
/// the newest messages hold, the event the reader's model last said they name, and the events added to the calendar.
struct ChipReading {
    private(set) var found: [ActionChips.Found] = []
    /// The event `ActionChips.mentioned` found.
    private(set) var mentioned: CalendarEntry?
    var added: [AddedEvent] = []

    /// Takes up what the newest messages hold. The event the model found before stays while its time is still named,
    /// so a body loading doesn't blink it away, until `read(mentioned:)` says what the model makes of them.
    mutating func read(_ found: [ActionChips.Found]) {
        self.found = found
        mentioned = mentioned.flatMap { ActionChips.names($0.start, in: found) ? $0 : nil }
    }

    /// Takes up the event the model found in the messages last read. Returns whether that changes it.
    mutating func read(mentioned: CalendarEntry?) -> Bool {
        defer { self.mentioned = mentioned }
        return mentioned != self.mentioned
    }

    func chips(now: Date) -> [ActionChip] {
        ActionChips.chips(from: found, mentioned: mentioned, added: added, now: now)
    }
}
