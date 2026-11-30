import EventKit
import EventKitUI
import MailCore
import UIKit

/// Offers a calendar entry in the system's own event sheet, filled in, for the reader to check and add, or cancel.
/// The sheet runs outside the app, so it needs no access to the reader's calendars, and the app never sees them.
final class CalendarEditing: NSObject, EKEventEditViewDelegate {
    /// How the sheet closed.
    enum Outcome {
        /// The reader added the event, as offered or changed.
        case added
        /// The reader cancelled, or deleted the event before adding it.
        case dismissed
    }

    /// One store for the app's life: Apple's advice, as making one is slow.
    private static let sharedStore = EKEventStore()
    private var store: EKEventStore { Self.sharedStore }
    /// Called once the sheet closes, however it does, so its presenter lets go of this and knows whether the event was
    /// added.
    private let finished: (Outcome) -> Void

    private init(finished: @escaping (Outcome) -> Void) {
        self.finished = finished
    }

    /// Shows the sheet over `presenter`. The returned object is the sheet's delegate, which the presenter keeps until
    /// `finished`.
    static func present(
        _ entry: CalendarEntry, from presenter: UIViewController, finished: @escaping (Outcome) -> Void
    ) -> CalendarEditing {
        let editing = CalendarEditing(finished: finished)
        let editor = EKEventEditViewController()
        editor.eventStore = editing.store
        editor.event = editing.event(for: entry)
        editor.editViewDelegate = editing
        presenter.present(editor, animated: true)
        return editing
    }

    private func event(for entry: CalendarEntry) -> EKEvent {
        let event = EKEvent(eventStore: store)
        event.title = entry.title
        event.timeZone = entry.timeZone
        event.isAllDay = entry.isAllDay
        event.startDate = entry.start
        // Without an end, an hour for a time and the day itself for a whole day, as Calendar's own default.
        event.endDate = entry.end ?? (entry.isAllDay ? entry.start : entry.start.addingTimeInterval(3600))
        event.location = entry.location
        return event
    }

    func eventEditViewController(
        _ controller: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction
    ) {
        controller.dismiss(animated: true)
        finished(action == .saved ? .added : .dismissed)
    }
}
