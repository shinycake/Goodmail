public import Foundation

/// One message's times, as an `EventReader` is asked about them.
public struct EventEmail: Hashable, Sendable {
    public let subject: String
    /// Who wrote it, as the message names them.
    public let sender: String
    /// The message's new words, without what it quotes.
    public let text: String
    public let sent: Date
    /// The upcoming times its words name, in the order they're written.
    public let times: [MentionedTime]

    public init(subject: String, sender: String, text: String, sent: Date, times: [MentionedTime]) {
        self.subject = subject
        self.sender = sender
        self.text = text
        self.sent = sent
        self.times = times
    }
}

/// A time an `EventReader` says is the reader's event, and what to call it in the calendar.
public struct NamedEvent: Hashable, Sendable {
    /// Its index in the email's `times`.
    public let time: Int
    /// What happens, as "Dinner with Maya"; `nil` when the reader gave no usable name, so the subject names it.
    public let title: String?

    public init(time: Int, title: String?) {
        self.time = time
        self.title = title
    }
}

/// What an `EventReader` made of an email's times.
public enum EventReading: Hashable, Sendable {
    /// A model read the email: these of its times are events, in the order the email names them. Empty when none
    /// is.
    case read([NamedEvent])
    /// No model could read it (Apple Intelligence off or missing, a language it doesn't read such as Hebrew, a
    /// refusal or a failure), so the rules decide (`EventCues`).
    case unread
}

/// Says which of the times an email names are events the reader would put in a calendar. MailSense implements it
/// with Apple's on-device model.
public protocol EventReader: Sendable {
    func events(in email: EventEmail) async -> EventReading
}
