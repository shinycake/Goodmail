import SwiftUI

/// Reply reminders: after how many days a question the reader sent, and nobody answered, comes back to the top of
/// the Inbox under No reply yet, or never.
struct ReplyRemindersSection: View {
    @AppStorage(ReplyReminderChoices.daysKey) private var days = ReplyReminderChoices.defaultDays

    var body: some View {
        Section {
            Picker(selection: $days) {
                ForEach(ReplyReminderChoices.dayChoices, id: \.self) { days in
                    Text(Self.title(days)).tag(days)
                }
            } label: {
                Text(
                    "Remind Me If No Reply", tableName: "ReplyReminders", bundle: .module,
                    comment: "Setting for bringing back sent questions nobody answered")
            }
        } footer: {
            Text(
                "A question you send from Goodmail that nobody answers comes back to the top of your Inbox. Only Goodmail shows it there; nothing changes on the server.",
                tableName: "ReplyReminders", bundle: .module, comment: "Explains reply reminders")
        }
    }

    private static func title(_ days: Int) -> String {
        guard days > 0 else {
            return String(
                localized: "Off", table: "ReplyReminders", bundle: .module, comment: "Reply reminders are off")
        }
        return String(
            localized: "After \(days) Days", table: "ReplyReminders", bundle: .module,
            comment: "How long a sent question waits for an answer before the reminder; the argument is a number")
    }
}
