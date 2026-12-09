public import Foundation

/// A mail alert in Notification Center, as its text reads, for Get Email from Notification: a Shortcuts Notification
/// automation hands that action the notification it ran on as text, and the action finds which alert it was, and so
/// which email.
public struct ShownAlert: Equatable, Sendable {
    public let thread: ThreadSummary.ID
    public let deliveredAt: Date
    /// The sender, on a new-mail alert.
    public let title: String
    /// The subject.
    public let subtitle: String
    /// The preview.
    public let body: String

    public init(thread: ThreadSummary.ID, deliveredAt: Date, title: String, subtitle: String, body: String) {
        self.thread = thread
        self.deliveredAt = deliveredAt
        self.title = title
        self.subtitle = subtitle
        self.body = body
    }

    /// The thread of the alert `text` shows, among `alerts`; with no text, the newest alert's.
    ///
    /// An alert is shown by the text when the text holds its subject or its preview: the sender alone could be any
    /// of their emails. Of those, the one whose parts the text holds most of wins, then the newest. Text no alert
    /// shows finds nothing, so a shortcut never acts on an email other than the one it ran for.
    public static func thread(shownAs text: String?, among alerts: [ShownAlert]) -> ThreadSummary.ID? {
        let newestFirst = alerts.sorted { $0.deliveredAt > $1.deliveredAt }
        let shown = fold(text ?? "")
        guard !shown.isEmpty else { return newestFirst.first?.thread }
        var best: (score: Int, thread: ThreadSummary.ID)?
        for alert in newestFirst {
            let score = alert.score(in: shown)
            if score > (best?.score ?? 0) { best = (score, alert.thread) }
        }
        return best?.thread
    }

    /// How much of this alert `shown` holds: nothing unless it holds the subject or the preview.
    private func score(in shown: String) -> Int {
        let holds = { (part: String) -> Bool in
            let part = Self.fold(part)
            return !part.isEmpty && shown.contains(part)
        }
        let content = [subtitle, body].filter(holds).count
        guard content > 0 else { return 0 }
        return content + (holds(title) ? 1 : 0)
    }

    /// Lowercased, with each run of white space one space, so line breaks and spacing Shortcuts adds don't count.
    private static func fold(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
