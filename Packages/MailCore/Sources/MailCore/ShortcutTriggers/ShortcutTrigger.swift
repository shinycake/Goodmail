import Foundation

/// Something that happens to the reader's mail that a Shortcuts automation can run on.
///
/// iOS has no way for an app to add a trigger of its own to Shortcuts (iOS 27.2). It has the Notification trigger,
/// which runs an automation when an app's notification arrives, matched by its title. So each trigger the reader turns
/// on makes Goodmail post a quiet notification titled with the trigger's name, carrying its email, which the
/// automation's Get Email from Notification action hands over with every field (ADR-057).
public enum ShortcutTrigger: String, CaseIterable, Codable, Hashable, Sendable {
    /// Any email from someone else.
    case newEmail
    /// An answer in a conversation: it names the message it answers, or its subject starts with "Re:".
    case reply
    /// An email that carries files.
    case attachment
    /// An email with a one-time code, as for signing in or confirming an address.
    case code
    /// An email that carries a calendar invitation.
    case invitation
    /// An email that names a total to pay or that was paid, as a receipt, an order or a bill.
    case receipt
    /// An email from a mailing list, one that says how to leave it.
    case newsletter

    /// Whether the email `facts` describes, which just arrived from someone else, sets it off. A conversation whose
    /// message isn't cached is judged by what its row shows: what only the body tells, it doesn't set off.
    public func fires(on facts: MailFacts) -> Bool {
        switch self {
        case .newEmail: true
        case .reply: facts.flag(.reply) == true
        case .attachment: facts.flag(.hasAttachments) == true
        case .newsletter: facts.flag(.hasUnsubscribe) == true
        case .receipt: facts.number(.totalAmount) != nil
        case .code:
            OneTimeCode(in: "\(facts.envelope.subject)\n\(facts.content?.bodyText ?? facts.envelope.snippet)") != nil
        case .invitation:
            (facts.content.map { $0.attachments + $0.inlineAttachments } ?? []).contains(where: \.isInvitation)
        }
    }

    /// The triggers among `triggers` that `facts` sets off, in the order the reader sees them.
    public static func fired(by facts: MailFacts, among triggers: Set<ShortcutTrigger>) -> [ShortcutTrigger] {
        allCases.filter { triggers.contains($0) && $0.fires(on: facts) }
    }
}

extension Attachment {
    /// An iCalendar file, as an invitation sends: `text/calendar`, or a `.ics` file under any type.
    var isInvitation: Bool {
        let type = mimeType.lowercased()
        return type.hasPrefix("text/calendar") || type == "application/ics"
            || filename.lowercased().hasSuffix(".ics")
    }
}
