public import MailCore
public import UserNotifications

/// The plain alert a thread gets at once (`NewMailDelivery`), and whether it is still what the thread shows when the
/// alert with its picture is ready to take its place, up to the whole wait later. Both go out under the thread's
/// identifier, where iOS keeps one alert: posting the second when the reader has dismissed or opened the first would
/// bring the alert back, and when a later push has put newer mail there, would put older words over it.
public enum PlainAlert {
    /// What a thread shows where its plain alert was posted.
    public enum Shown: Equatable, Sendable {
        /// The plain alert this delivery posted.
        case plain
        /// Another alert, as a later push's for newer mail in the thread.
        case another
        /// No alert: the reader dismissed or opened it, or iOS doesn't list it yet.
        case nothing
    }

    /// How long iOS is given to list an alert just posted, when a thread shows nothing.
    static let listing = Duration.milliseconds(250)
    private static let postedBy = "goodmailPlainAlertOf"

    /// Marks `alert` as the plain alert posted by the delivery `token` names, which is one push's.
    public static func mark(_ alert: UNMutableNotificationContent, postedBy token: String) {
        alert.userInfo[postedBy] = token
    }

    /// What `delivered`, the alert a thread shows, is to the delivery `token` names.
    public static func shown(_ delivered: UNNotificationContent?, postedBy token: String) -> Shown {
        guard let delivered else { return .nothing }
        return delivered.userInfo[postedBy] as? String == token ? .plain : .another
    }

    /// Whether the thread still shows the plain alert, as `look` finds it. iOS lists an alert a moment after it is
    /// posted, and a sender's picture kept on the device is found sooner than that, so a thread that shows nothing
    /// is looked at once more after `pause`.
    public static func isStillShown(look: () async -> Shown, pause: () async -> Void) async -> Bool {
        switch await look() {
        case .plain:
            return true
        case .another:
            return false
        case .nothing:
            await pause()
            return await look() == .plain
        }
    }

    /// Whether `thread` still shows the plain alert the delivery `token` names posted for it.
    @concurrent public static func isStillShown(for thread: ThreadSummary.ID, postedBy token: String) async -> Bool {
        let identifier = NewMailAlert.identifier(for: thread)
        return await isStillShown(
            look: {
                let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
                return shown(delivered.first { $0.request.identifier == identifier }?.request.content, postedBy: token)
            },
            // Cut short when the wait for the pictures is over: by then the alert has long been listed.
            pause: { try? await Task.sleep(for: listing) })
    }
}
