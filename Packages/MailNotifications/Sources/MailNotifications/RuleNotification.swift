public import AppIntents
import Foundation
public import MailCore
public import UserNotifications

/// The notification a Shortcuts automation runs on (ADR-057): one a rule asks for (`RuleAction.notify`), titled with
/// its keyword, or one for a trigger the reader turned on (`ShortcutTrigger`), titled with the trigger's name. A
/// Shortcuts Notification automation on Goodmail's notifications with that title runs on it, and its Get Email from
/// Notification action finds the email it names. It names its message's thread, so a tap opens it and the new-mail
/// actions work on it.
public enum RuleNotification {
    /// Where these notifications stack, apart from each account's new mail.
    static let threadIdentifier = "rules"
    /// Where the userInfo names the message that set it off, beside its thread (`AlertedThread`).
    static let messageKey = "messageID"
    private static let log = MailLog(category: "rules")

    /// The App Intents entities an alert is about, so Siri and Shortcuts can act on its email. The app and the
    /// extension supply them from MailIntents, which this package doesn't link.
    public typealias Entities = @Sendable (RuleAlert) -> [EntityIdentifier]

    public static func request(
        for alert: RuleAlert, in account: Account, entities: Entities = { _ in [] }
    ) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.subtitle = alert.sender.displayName
        content.body =
            alert.subject.isEmpty
            ? String(localized: "No Subject", bundle: .module, comment: "Alert subtitle for mail without a subject")
            : alert.subject
        let name: String
        switch alert.reason {
        case .rule(let rule, let keyword):
            content.title = keyword
            content.sound = .default
            name = rule
        case .trigger(let trigger):
            // There to set off an automation, not to tell the reader: in the list, without a sound or a banner.
            content.title = trigger.notificationTitle
            content.interruptionLevel = .passive
            name = "trigger:\(trigger.rawValue)"
        }
        content.categoryIdentifier = NewMailAlert.categoryID
        content.threadIdentifier = threadIdentifier
        content.targetContentIdentifier = NewMailAlert.identifier(for: alert.thread)
        content.filterCriteria = account.id.rawValue
        var info = AlertedThread.userInfo(for: alert.thread)
        info[messageKey] = alert.message?.messageID
        content.userInfo = info
        content.appEntityIdentifiers = entities(alert)
        // One per rule or trigger and thread: the same one matching a later reply replaces it.
        return UNNotificationRequest(
            identifier: "\(DeliveredAlert.rulePrefix)\(name)/\(NewMailAlert.identifier(for: alert.thread))",
            content: content,
            trigger: nil)
    }

    /// Each alert's notification. One iOS refuses is logged and left out; the mail is as the rules left it either way.
    public static func post(_ alerts: [RuleAlert], in account: Account, entities: Entities = { _ in [] }) async {
        let center = UNUserNotificationCenter.current()
        for alert in alerts {
            do {
                try await center.add(request(for: alert, in: account, entities: entities))
            } catch {
                log.error("Couldn't post a rule's notification", error)
            }
        }
    }

    /// The email a delivered notification of these names: its thread, and the message that set it off when known.
    public static func email(in userInfo: [AnyHashable: Any]) -> (thread: ThreadSummary.ID, message: Message.ID?)? {
        guard let thread = AlertedThread.thread(in: userInfo) else { return nil }
        let message = (userInfo[messageKey] as? String).map { Message.ID(accountID: thread.accountID, messageID: $0) }
        return (thread, message)
    }
}

extension ShortcutTrigger {
    /// The title of the trigger's notification, which the reader types into the Shortcuts automation, so it never
    /// changes once shipped.
    public var notificationTitle: String {
        switch self {
        case .newEmail:
            String(
                localized: "New Email", table: "ShortcutTriggers", bundle: .module,
                comment: "Title of the notification that sets off a Shortcuts automation on any new email")
        case .reply:
            String(
                localized: "New Reply", table: "ShortcutTriggers", bundle: .module,
                comment: "Title of the notification that sets off a Shortcuts automation on a reply")
        case .attachment:
            String(
                localized: "New Email with Attachments", table: "ShortcutTriggers", bundle: .module,
                comment: "Title of the notification that sets off a Shortcuts automation on an email with files")
        case .code:
            String(
                localized: "New Sign-In Code", table: "ShortcutTriggers", bundle: .module,
                comment:
                    "Title of the notification that sets off a Shortcuts automation on an email with a one-time code")
        case .invitation:
            String(
                localized: "New Invitation", table: "ShortcutTriggers", bundle: .module,
                comment: "Title of the notification that sets off a Shortcuts automation on a calendar invitation")
        case .receipt:
            String(
                localized: "New Receipt", table: "ShortcutTriggers", bundle: .module,
                comment: "Title of the notification that sets off a Shortcuts automation on a receipt, order or bill")
        case .newsletter:
            String(
                localized: "New Newsletter", table: "ShortcutTriggers", bundle: .module,
                comment: "Title of the notification that sets off a Shortcuts automation on mailing list email")
        }
    }
}
