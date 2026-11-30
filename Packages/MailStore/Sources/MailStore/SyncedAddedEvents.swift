import Foundation
import MailCore

/// The events the reader added to their calendar from each conversation (ADR-056), so a chip tapped on the iPhone shows
/// the event in the calendar on the Mac too. Each event is an element of its own, so two devices adding two events to
/// one conversation keep both. Events go a day after they start, so removals are remembered for a month, as snoozes'
/// are, which keeps the record small.
struct SyncedAddedEvents: SettingsFamily {
    let database: MailDatabase
    let name = MailDatabase.SyncedMailGroup.addedEvents
    let removalMemory: TimeInterval = 30 * 24 * 60 * 60

    func local() throws -> LocalSettings {
        let accounts = Set(try database.accounts().map(\.id))
        let encoder = JSONEncoder()
        // Sorted keys, so the same event always reads the same and isn't taken for an edit.
        encoder.outputFormatting = .sortedKeys
        var values: [String: Data] = [:]
        for (thread, events) in try database.allAddedEvents() where accounts.contains(thread.accountID) {
            for event in events { values[Self.element(event, in: thread)] = try encoder.encode(event) }
        }
        return LocalSettings(values, scope: .threads(of: accounts))
    }

    func apply(_ changes: [String: SettingChange]) throws {
        var added: [(AddedEvent, ThreadSummary.ID)] = []
        var removed: [(Date, ThreadSummary.ID)] = []
        for (element, change) in changes {
            guard let (start, thread) = Self.event(named: element) else { continue }
            switch change {
            case .set(let data):
                // An event a newer build wrote in a form this one can't read is left as it is here.
                guard let event = try? JSONDecoder().decode(AddedEvent.self, from: data) else { continue }
                added.append((event, thread))
            case .removed:
                removed.append((start, thread))
            }
        }
        try database.takeUpAddedEvents(added: added, removed: removed)
    }

    /// An event's name: its account, a slash, its start in whole seconds since 1970, a slash, and its thread. It reads
    /// as a thread of the account (`ThreadSummary.ID(syncedElement:)`), so a device leaves alone the events of
    /// accounts it doesn't have.
    static func element(_ event: AddedEvent, in thread: ThreadSummary.ID) -> String {
        ThreadSummary.ID(
            accountID: thread.accountID, threadID: "\(Int64(event.start.timeIntervalSince1970))/\(thread.threadID)"
        ).syncedElement
    }

    /// The start and thread `element` names, or `nil` for an element that names no event.
    static func event(named element: String) -> (start: Date, thread: ThreadSummary.ID)? {
        guard let named = ThreadSummary.ID(syncedElement: element),
            let slash = named.threadID.firstIndex(of: "/"),
            let seconds = Int64(named.threadID[..<slash])
        else { return nil }
        let thread = String(named.threadID[named.threadID.index(after: slash)...])
        guard !thread.isEmpty else { return nil }
        return (
            Date(timeIntervalSince1970: TimeInterval(seconds)),
            ThreadSummary.ID(accountID: named.accountID, threadID: thread)
        )
    }
}
