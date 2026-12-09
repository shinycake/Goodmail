public import AppIntents
import Foundation
import MailCore
import UserNotifications

/// Gets the email a Goodmail alert is about, so a Shortcuts Notification automation on Goodmail's alerts can read the
/// whole email: sender, recipients, subject, body, prices and attachments, rather than only what the alert shows.
/// It finds the alert by the text the automation hands it (ADR-057).
public struct GetEmailFromNotificationIntent: AppIntent {
    public static let title: LocalizedStringResource = LocalizedStringResource(
        "Get Email from Notification", table: "ShortcutFlow")
    public static let description = IntentDescription(
        LocalizedStringResource(
            "Gets the email a Goodmail notification is about, with its sender, recipients, subject, whole body and attachments. In a Notification automation, pass it the Shortcut Input. Without a notification it gets the email of the newest Goodmail notification.",
            table: "ShortcutFlow"))

    @Parameter(title: LocalizedStringResource("Notification", table: "ShortcutFlow"))
    public var notification: String?

    @Dependency private var host: any MailIntentsHost

    public init() {}

    public static var parameterSummary: some ParameterSummary {
        Summary("Get the email from \(\.$notification)", table: "ShortcutFlow")
    }

    public func perform() async throws -> some IntentResult & ReturnsValue<MessageEntity> {
        let accounts = try await host.accounts()
        let shown = await UNUserNotificationCenter.current().deliveredNotifications().compactMap { delivered in
            ShownAlert(delivered, accounts: accounts)
        }
        let message = try await Catalog(host: host).email(shownAs: notification, among: shown)
        return .result(value: message)
    }
}

extension ShownAlert {
    /// A delivered alert that names an email: a new-mail alert, a snooze alarm or a rule's notification. `nil` for any
    /// other, such as a placeholder.
    init?(_ notification: UNNotification, accounts: [Account]) {
        let request = notification.request
        let content = request.content
        guard
            let thread = DeliveredAlert(
                identifier: request.identifier, userInfo: content.userInfo, deliveredAt: notification.date,
                accounts: accounts)?.thread ?? AlertedThread.thread(in: content.userInfo)
        else { return nil }
        self.init(
            thread: thread, deliveredAt: notification.date, title: content.title, subtitle: content.subtitle,
            body: content.body)
    }
}

extension Catalog {
    /// The newest message of the conversation of the alert `text` shows, downloaded when the device doesn't hold it.
    func email(shownAs text: String?, among alerts: [ShownAlert]) async throws -> MessageEntity {
        guard let thread = ShownAlert.thread(shownAs: text, among: alerts) else { throw IntentError.noAlert }
        guard let message = try await messages(ofThreads: [EntityID.string(thread)], latestOnly: true).last else {
            throw IntentError.gone
        }
        return message
    }
}
