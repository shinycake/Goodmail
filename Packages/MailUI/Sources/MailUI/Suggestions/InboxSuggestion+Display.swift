import Foundation
import MailCore

/// How the Inbox names a suggestion: what it does, why, and who it's from, and whose choice it was.
extension InboxSuggestion {
    /// "Archive 12 newsletters".
    var title: String {
        let count = members.count
        return switch kind {
        case .signInCodes:
            String(
                localized: "Delete \(count) sign-in codes", table: "SuggestionKinds", bundle: .module,
                comment: "Inbox suggestion to delete expired one-time codes; the argument is how many emails")
        case .pastBookings:
            String(
                localized: "Archive \(count) past bookings", table: "SuggestionKinds", bundle: .module,
                comment:
                    "Inbox suggestion to archive flights, stays and tickets that are over; the argument is how many")
        case .deliveries:
            String(
                localized: "Archive \(count) delivery updates", table: "SuggestionKinds", bundle: .module,
                comment: "Inbox suggestion to archive shipping emails for parcels that came; the argument is how many")
        case .receipts:
            String(
                localized: "Archive \(count) receipts", table: "SuggestionKinds", bundle: .module,
                comment: "Inbox suggestion to archive receipts; the argument is how many")
        case .stalePromotions:
            String(
                localized: "Delete \(count) old promotions", table: "SuggestionKinds", bundle: .module,
                comment: "Inbox suggestion to delete promotions over a month old; the argument is how many")
        case .promotions:
            String(
                localized: "Archive \(count) promotions", table: "SuggestionKinds", bundle: .module,
                comment: "Inbox suggestion to archive promotions over three days old; the argument is how many")
        case .social:
            String(
                localized: "Archive \(count) social updates", table: "SuggestionKinds", bundle: .module,
                comment: "Inbox suggestion to archive social network emails; the argument is how many")
        case .notifications:
            String(
                localized: "Archive \(count) notifications", table: "SuggestionKinds", bundle: .module,
                comment: "Inbox suggestion to archive services' notices the reader read; the argument is how many")
        case .newsletters:
            String(
                localized: "Archive \(count) newsletters", table: "SuggestionKinds", bundle: .module,
                comment: "Inbox suggestion to archive newsletters the reader read; the argument is how many")
        case .unopened:
            String(
                localized: "Archive \(count) unopened emails", table: "SuggestionKinds", bundle: .module,
                comment:
                    "Inbox suggestion to archive list and service mail left unread for a week; the argument is how many"
            )
        case .sender:
            String(
                localized: "Archive \(count) from \(senderName)", table: "SuggestionKinds", bundle: .module,
                comment: "Inbox suggestion to archive one sender's pile; the arguments are how many and who")
        }
    }

    /// Why, and who from: "You've read them. From Stratechery, Substack and 4 more."
    var subtitle: String {
        let reason = members.count == 1 ? oneReason : self.reason
        if case .sender = kind { return reason }
        return reason + " " + Self.from(leadingSenders())
    }

    /// Why the Inbox suggests it, of several conversations.
    private var reason: String {
        switch kind {
        case .signInCodes:
            String(
                localized: "They've expired.", table: "SuggestionKinds", bundle: .module,
                comment: "Why the Inbox suggests deleting one-time codes")
        case .pastBookings:
            String(
                localized: "They're over.", table: "SuggestionKinds", bundle: .module,
                comment: "Why the Inbox suggests archiving bookings")
        case .deliveries:
            String(
                localized: "They've arrived.", table: "SuggestionKinds", bundle: .module,
                comment: "Why the Inbox suggests archiving delivery updates")
        case .receipts, .newsletters, .notifications:
            String(
                localized: "You've read them.", table: "SuggestionKinds", bundle: .module,
                comment: "Why the Inbox suggests archiving receipts, newsletters or notifications")
        case .stalePromotions:
            String(
                localized: "More than a month old.", table: "SuggestionKinds", bundle: .module,
                comment: "Why the Inbox suggests deleting old promotions")
        case .promotions:
            String(
                localized: "More than 3 days old.", table: "SuggestionKinds", bundle: .module,
                comment: "Why the Inbox suggests archiving promotions")
        case .social:
            String(
                localized: "More than a day old.", table: "SuggestionKinds", bundle: .module,
                comment: "Why the Inbox suggests archiving social updates")
        case .unopened:
            String(
                localized: "Unopened for over a week.", table: "SuggestionKinds", bundle: .module,
                comment: "Why the Inbox suggests archiving emails left unread")
        case .sender:
            String(
                localized: "All more than a day old.", table: "SuggestionKinds", bundle: .module,
                comment: "Why the Inbox suggests archiving one sender's pile")
        }
    }

    /// Why the Inbox suggests it, of one conversation.
    private var oneReason: String {
        switch kind {
        case .signInCodes:
            String(
                localized: "It's expired.", table: "SuggestionKinds", bundle: .module,
                comment: "Why the Inbox suggests deleting one one-time code")
        case .pastBookings:
            String(
                localized: "It's over.", table: "SuggestionKinds", bundle: .module,
                comment: "Why the Inbox suggests archiving one booking")
        case .deliveries:
            String(
                localized: "It's arrived.", table: "SuggestionKinds", bundle: .module,
                comment: "Why the Inbox suggests archiving one delivery update")
        case .receipts, .newsletters, .notifications:
            String(
                localized: "You've read it.", table: "SuggestionKinds", bundle: .module,
                comment: "Why the Inbox suggests archiving one receipt, newsletter or notification")
        case .stalePromotions:
            String(
                localized: "It's more than a month old.", table: "SuggestionKinds", bundle: .module,
                comment: "Why the Inbox suggests deleting one old promotion")
        case .promotions:
            String(
                localized: "It's more than 3 days old.", table: "SuggestionKinds", bundle: .module,
                comment: "Why the Inbox suggests archiving one promotion")
        case .social:
            String(
                localized: "It's more than a day old.", table: "SuggestionKinds", bundle: .module,
                comment: "Why the Inbox suggests archiving one social update")
        case .unopened:
            String(
                localized: "It's been unopened for over a week.", table: "SuggestionKinds", bundle: .module,
                comment: "Why the Inbox suggests archiving one email left unread")
        case .sender:
            // A pile is never one conversation.
            reason
        }
    }

    /// "From Stratechery, Substack and 4 more."
    private static func from(_ senders: (names: [String], others: Int)) -> String {
        switch (senders.names.count, senders.others) {
        case (1, _):
            String(
                localized: "From \(senders.names[0]).", table: "SuggestionKinds", bundle: .module,
                comment: "Who an Inbox suggestion's emails are from, one sender")
        case (_, 0):
            String(
                localized: "From \(senders.names[0]) and \(senders.names[1]).", table: "SuggestionKinds",
                bundle: .module, comment: "Who an Inbox suggestion's emails are from, two senders")
        default:
            String(
                localized: "From \(senders.names[0]), \(senders.names[1]) and \(senders.others) more.",
                table: "SuggestionKinds", bundle: .module,
                comment: "Who an Inbox suggestion's emails are from: two senders, and how many others")
        }
    }

    /// The pile's sender, by the name on their newest email.
    private var senderName: String {
        members.first?.sender.displayName ?? ""
    }

    /// Apple Intelligence's symbol when its model had a hand in the choice, as everything its models make carries;
    /// sparkles for one the rules made.
    var symbol: String {
        switch chooser {
        case .appleIntelligence: "apple.intelligence"
        case .rules: "sparkles"
        }
    }

    /// Who suggests it, as VoiceOver and the review's heading say.
    var suggestedBy: String {
        switch chooser {
        case .appleIntelligence:
            String(
                localized: "Suggested by Apple Intelligence", table: "Suggestions", bundle: .module,
                comment: "Says Apple's model chose an Inbox suggestion's emails")
        case .rules:
            String(
                localized: "Suggested", table: "Suggestions", bundle: .module,
                comment: "Says Goodmail's rules chose an Inbox suggestion's emails")
        }
    }
}

extension InboxSuggestion.Action {
    /// What the review's picker calls it.
    var name: String {
        switch self {
        case .archive:
            String(localized: "Archive", table: "Suggestions", bundle: .module, comment: "Inbox suggestion action")
        case .delete:
            String(localized: "Delete", table: "Suggestions", bundle: .module, comment: "Inbox suggestion action")
        case .markRead:
            String(
                localized: "Mark as Read", table: "Suggestions", bundle: .module, comment: "Inbox suggestion action")
        case .unsubscribeAndArchive:
            String(
                localized: "Unsubscribe and Archive", table: "Suggestions", bundle: .module,
                comment: "Inbox suggestion action: leaves the sender's mailing list and archives their mail")
        }
    }

    var symbol: String {
        switch self {
        case .archive: "archivebox"
        case .delete: "trash"
        case .markRead: "envelope.open"
        case .unsubscribeAndArchive: "envelope.badge.minus"
        }
    }

    /// The review's button: "Archive 11 Conversations".
    func title(count: Int) -> String {
        switch self {
        case .archive:
            String(
                localized: "Archive \(count) Conversations", table: "Suggestions", bundle: .module,
                comment: "Button that archives the conversations left checked in an Inbox suggestion")
        case .delete:
            String(
                localized: "Delete \(count) Conversations", table: "Suggestions", bundle: .module,
                comment: "Button that deletes the conversations left checked in an Inbox suggestion")
        case .markRead:
            String(
                localized: "Mark \(count) Conversations as Read", table: "Suggestions", bundle: .module,
                comment: "Button that marks the conversations left checked in an Inbox suggestion read")
        case .unsubscribeAndArchive:
            String(
                localized: "Unsubscribe and Archive \(count)", table: "Suggestions", bundle: .module,
                comment: "Button that leaves the sender's list and archives the conversations left checked")
        }
    }
}

/// The words the suggestions share.
enum SuggestionText {
    static let notNow = String(
        localized: "Not Now", table: "Suggestions", bundle: .module,
        comment: "Puts an Inbox suggestion aside without doing it")

    static func more(_ count: Int) -> String {
        String(
            localized: "\(count) more suggestions", table: "Suggestions", bundle: .module,
            comment: "VoiceOver: how many more Inbox suggestions wait behind the one shown")
    }

    static let reviewHint = String(
        localized: "Shows the conversations to review.", table: "Suggestions", bundle: .module,
        comment: "VoiceOver hint on an Inbox suggestion")

    static let included = String(
        localized: "Included", table: "Suggestions", bundle: .module,
        comment: "VoiceOver: a conversation that the suggestion's action will take")

    static let leftOut = String(
        localized: "Left out", table: "Suggestions", bundle: .module,
        comment: "VoiceOver: a conversation the reader unchecked, which the suggestion's action leaves alone")

    static let cancel = String(
        localized: "Cancel", table: "Suggestions", bundle: .module, comment: "Closes an Inbox suggestion's review")

    static let action = String(
        localized: "Action", table: "Suggestions", bundle: .module,
        comment: "Label of the picker for what an Inbox suggestion does")

    static let nothingToClear = String(
        localized: "Nothing to clear out", table: "Suggestions", bundle: .module,
        comment: "Top of the Inbox when it has no batch suggestions")

    static let nothingToClearHint = String(
        localized: "Mail you're done with gathers here, ready to clear in one go.", table: "Suggestions",
        bundle: .module, comment: "Under 'Nothing to clear out' at the top of the Inbox: what shows there")

    static let options = String(
        localized: "Options", table: "Suggestions", bundle: .module,
        comment: "VoiceOver: the menu beside an Inbox suggestion")
}

extension SuggestionText {
    /// "+2": how many more suggestions wait behind the one shown.
    static func moreBadge(_ count: Int) -> String {
        String(
            localized: "+\(count)", table: "Suggestions", bundle: .module,
            comment: "Badge on the Inbox suggestion: how many more wait behind it")
    }
}
