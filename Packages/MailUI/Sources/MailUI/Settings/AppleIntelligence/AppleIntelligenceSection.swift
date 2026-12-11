import MailCore
import MailSense
import SwiftUI

/// Apple Intelligence in Goodmail: one switch for every feature that uses Apple's models, whether a request that
/// can't run on this device may go to Private Cloud Compute, and each feature's own switch. Apple's guidance is to
/// say where AI is used and let people turn it off; the footer says what is read where. The choices stay on this
/// device, since each device has its own models.
struct AppleIntelligenceSection: View {
    @AppStorage(SenseChoices.isOnKey) private var isOn = true
    @AppStorage(SenseChoices.allowsPrivateCloudKey) private var allowsPrivateCloud = true
    @AppStorage(SmartSnooze.isOnKey) private var smartSnooze = true
    @AppStorage(ListSummaries.isOnKey) private var summaries = true
    @AppStorage(CatchUpChoice.isOnKey) private var catchUp = true
    @AppStorage(SearchByMeaning.isOnKey) private var searchByMeaning = true
    @AppStorage(InboxSuggestionChoice.isOnKey) private var inboxSuggestions = true
    @State private var status: SenseStatus?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Section {
            Toggle(isOn: $isOn) {
                Text(
                    "Use Apple Intelligence", tableName: "AppleIntelligence", bundle: .module,
                    comment: "Setting that lets Goodmail use Apple's models")
            }
            if isOn {
                if let note = status.flatMap(AppleIntelligenceNote.init) {
                    Label(note.text, systemImage: note.symbol)
                        .foregroundStyle(.secondary)
                }
                if SenseChoices.isPrivateCloudEntitled {
                    Toggle(isOn: $allowsPrivateCloud) {
                        Text(
                            "Private Cloud Compute", tableName: "AppleIntelligence", bundle: .module,
                            comment: "Setting that lets requests this device can't answer go to Apple's servers")
                    }
                }
            }
            Toggle(isOn: $smartSnooze) {
                Text(
                    "Smart Snooze", tableName: "AppleIntelligence", bundle: .module,
                    comment: "Setting for snooze times suggested from an email's content")
            }
            Toggle(isOn: $catchUp) {
                Text(
                    "Catch Up", tableName: "AppleIntelligence", bundle: .module,
                    comment: "Setting for the card that sums up new messages in a long conversation")
            }
            Toggle(isOn: $inboxSuggestions) {
                Text(
                    "Inbox Suggestions", tableName: "AppleIntelligence", bundle: .module,
                    comment:
                        "Setting for the row atop the Inbox that suggests clearing out mail the reader is done with")
            }
            if isOn {
                Toggle(isOn: $summaries) {
                    Text(
                        "Summaries in the List", tableName: "AppleIntelligence", bundle: .module,
                        comment: "Setting for one-line summaries of long emails in the mailbox list")
                }
                Toggle(isOn: $searchByMeaning) {
                    Text(
                        "Search by Meaning", tableName: "AppleIntelligence", bundle: .module,
                        comment: "Setting for search results Apple Intelligence finds by what the search means")
                }
            }
        } header: {
            Label {
                Text(
                    "Apple Intelligence", tableName: "AppleIntelligence", bundle: .module,
                    comment: "Heading of the settings for features that use Apple's models")
            } icon: {
                Image(systemName: "apple.intelligence")
            }
        } footer: {
            Text(footer)
        }
        // Again on coming back from the Settings app, where Apple Intelligence is turned on, and every few seconds
        // while the model downloads, so the note goes when it's ready.
        .task(id: [isOn, allowsPrivateCloud, scenePhase == .active]) {
            while !Task.isCancelled {
                status = SenseStatus.current()
                guard case .on(.unavailable(.notReady), _) = status else { return }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private var footer: String {
        let snooze = String(
            localized:
                "Smart Snooze suggests times from the dates in an email, such as the day before a flight. Suggestions can be wrong.",
            table: "AppleIntelligence", bundle: .module, comment: "Explains Smart Snooze")
        let suggestions =
            inboxSuggestions
            ? " "
                + (isOn
                    ? String(
                        localized:
                            "Inbox Suggestions offers to clear out mail you're done with, such as old codes and newsletters you read.",
                        table: "AppleIntelligence", bundle: .module, comment: "Explains Inbox Suggestions")
                    : String(
                        localized:
                            "With Apple Intelligence off, Inbox Suggestions come from simple rules, such as old codes and newsletters you read.",
                        table: "AppleIntelligence", bundle: .module,
                        comment: "Explains Inbox Suggestions without Apple Intelligence"))
            : ""
        guard isOn else {
            return snooze + " "
                + String(
                    localized: "With Apple Intelligence off, the times come from the dates alone.",
                    table: "AppleIntelligence", bundle: .module,
                    comment: "Explains Smart Snooze without Apple Intelligence") + suggestions
        }
        let catchUp =
            catchUp
            ? " "
                + String(
                    localized:
                        "When several messages came since you last read a conversation, Catch Up sums them up above the first.",
                    table: "AppleIntelligence", bundle: .module, comment: "Explains Catch Up")
            : ""
        let summaries =
            summaries
            ? " "
                + String(
                    localized:
                        "Long newsletters and conversations get a one-line summary in the list, marked with the Apple Intelligence symbol.",
                    table: "AppleIntelligence", bundle: .module, comment: "Explains Summaries in the List")
            : ""
        let meaning =
            searchByMeaning
            ? " "
                + String(
                    localized:
                        "Search also shows mail that means what you typed, below the mail that holds its words.",
                    table: "AppleIntelligence", bundle: .module, comment: "Explains Search by Meaning")
            : ""
        let onDevice = String(
            localized: "Apple's model reads the email on this device.", table: "AppleIntelligence", bundle: .module,
            comment: "Says where Apple's model reads an email")
        let canRunHere = status != .on(onDevice: .unavailable(.deviceNotEligible), privateCloud: nil)
        guard SenseChoices.isPrivateCloudEntitled, allowsPrivateCloud else {
            return canRunHere
                ? snooze + catchUp + suggestions + summaries + meaning + " " + onDevice : snooze + catchUp + suggestions
        }
        return snooze + catchUp + suggestions + summaries + meaning + " " + onDevice + " "
            + String(
                localized:
                    "When it can't, Private Cloud Compute reads it on Apple's servers, which don't keep it and which Apple can't see into.",
                table: "AppleIntelligence", bundle: .module, comment: "Explains Private Cloud Compute")
    }
}

/// Why Apple's models can't help right now, when they can't.
private struct AppleIntelligenceNote {
    let text: String
    let symbol: String

    init?(_ status: SenseStatus) {
        guard case .on(let onDevice, let privateCloud) = status else { return nil }
        switch (onDevice, privateCloud) {
        case (_, .limitReached(let resetsAt)?):
            text =
                if let resetsAt {
                    String(
                        localized:
                            "Private Cloud Compute requests are used up until \(ScheduledTime.text(for: resetsAt)).",
                        table: "AppleIntelligence", bundle: .module,
                        comment: "Says the day's Private Cloud Compute requests are used up, and when they return")
                } else {
                    String(
                        localized: "Private Cloud Compute requests are used up for today.",
                        table: "AppleIntelligence", bundle: .module,
                        comment: "Says the day's Private Cloud Compute requests are used up")
                }
            symbol = "hourglass"
        case (.ready, _), (_, .ready?):
            return nil
        case (.unavailable(.deviceNotEligible), _):
            text = String(
                localized: "This device can't run Apple Intelligence.", table: "AppleIntelligence", bundle: .module,
                comment: "Says the device doesn't support Apple Intelligence")
            symbol = "exclamationmark.circle"
        case (.unavailable(.appleIntelligenceOff), _):
            text = String(
                localized: "Turn on Apple Intelligence in the Settings app to use it here.",
                table: "AppleIntelligence", bundle: .module,
                comment: "Says Apple Intelligence is off in the system's Settings")
            symbol = "exclamationmark.circle"
        case (.unavailable(.notReady), _):
            text = String(
                localized: "Apple Intelligence is getting ready.", table: "AppleIntelligence", bundle: .module,
                comment: "Says Apple's model is still downloading")
            symbol = "arrow.down.circle"
        }
    }
}
