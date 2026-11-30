import MailCore
import UIKit

extension UIDeferredMenuElement {
    /// The suggested snooze times, as a section that fills in on its own: UIKit shows its spinner meanwhile, so the
    /// usual times below work at once and the menu never jumps once open.
    static func smartSnooze(_ offer: SmartSnoozeOffer, until: @escaping (Date) -> Void) -> UIDeferredMenuElement {
        .uncached { completion in
            guard let email = offer.email() else { return completion([]) }
            if let reading = offer.snooze.keptReading(for: email) {
                return completion(section(for: reading, until: until))
            }
            // The menu's completion owns this task's result: UIKit calls nothing when a menu closes, so the wait is
            // bounded instead, and the reading it waited for stays with the advisor for the next menu.
            let snooze = offer.snooze
            Task {
                let reading = await withTaskGroup(of: SnoozeReading?.self) { group in
                    group.addTask { await snooze.reading(for: email) }
                    group.addTask {
                        try? await Task.sleep(for: SmartSnoozeMenu.longestWait)
                        return nil
                    }
                    defer { group.cancelAll() }
                    return await group.next() ?? nil
                }
                completion(reading.map { section(for: $0, until: until) } ?? [])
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
        return [
            UIMenu(
                title: SmartSnoozeMenu.heading, image: UIImage(systemName: "apple.intelligence"),
                options: .displayInline, children: actions)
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
