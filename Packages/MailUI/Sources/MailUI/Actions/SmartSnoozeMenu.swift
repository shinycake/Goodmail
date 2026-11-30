import MailCore
import UIKit

extension UIDeferredMenuElement {
    /// The suggested snooze times, as a section that fills in on its own: UIKit shows its spinner meanwhile, so the
    /// usual times below work at once. Someone opened this menu, so its reading may use Private Cloud Compute.
    static func smartSnooze(_ offer: SmartSnoozeOffer, until: @escaping (Date) -> Void) -> UIDeferredMenuElement {
        .uncached { completion in
            guard let email = offer.email() else { return completion([]) }
            if let reading = offer.snooze.keptReading(for: email) {
                return completion(section(for: reading, until: until))
            }
            // The menu's completion owns this task's result. UIKit says nothing when a menu closes, so the wait is
            // bounded instead; giving up leaves a reading the conversation is still reading ahead to go on, and stops
            // one only this menu wanted.
            let snooze = offer.snooze
            Task {
                let reading = await Deadline.run(within: SmartSnoozeMenu.longestWait) {
                    await snooze.reading(for: email, reach: .anyModel)
                }
                completion(reading.flatMap { $0 }.map { section(for: $0, until: until) } ?? [])
            }
        }
    }

    private static func section(for reading: SnoozeReading, until: @escaping (Date) -> Void) -> [UIMenuElement] {
        let choices = SmartSnooze.choices(for: reading)
        guard !choices.isEmpty else { return [] }
        let actions = choices.map { choice in
            let action = UIAction(title: choice.title, image: UIImage(systemName: choice.symbol)) { _ in
                until(choice.date)
            }
            action.subtitle = ScheduledTime.text(for: choice.date)
            return action
        }
        // Apple Intelligence's symbol only when its model chose the times, not for the dates alone.
        let symbol =
            switch reading.source {
            case .onDevice, .privateCloud: "apple.intelligence"
            case .detectorOnly: "calendar.badge.clock"
            }
        return [
            UIMenu(
                title: SmartSnoozeMenu.heading, image: UIImage(systemName: symbol), options: .displayInline,
                children: actions)
        ]
    }
}

enum SmartSnoozeMenu {
    /// How long a menu waits for a reading before it shows the usual times alone.
    nonisolated static let longestWait: Duration = .seconds(10)

    static var heading: String {
        String(
            localized: "Suggested", table: "SmartSnooze", bundle: .module,
            comment: "Heading of the snooze times suggested from the email's content")
    }
}
