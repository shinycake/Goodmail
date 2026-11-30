/// One date in an email worth coming back to, and when around it: a model's reading of a `SnoozeCandidate`, or
/// the plain default when no model can read the email.
public struct SnoozePick: Equatable, Sendable {
    /// What happens at the date.
    public enum Kind: String, CaseIterable, Sendable {
        case travel, meeting, appointment, deadline, delivery, event
    }

    /// When the reader would want the email back, relative to the date.
    public enum Moment: String, CaseIterable, Sendable {
        /// To get ready: the morning of the day before, or a couple of hours before when it's soon.
        case before
        /// When it starts, as for a sale that opens or a call to make then.
        case at
        /// Once it's over, as for a delivery that should have come or a meeting to follow up.
        case after
    }

    /// The candidate's position in `SnoozeReading.candidates`.
    public var candidate: Int
    public var moment: Moment
    public var kind: Kind?
    /// A few words for it in the app's language, such as "flight to Rome". `nil` when no model named it.
    public var name: String?

    public init(candidate: Int, moment: Moment, kind: Kind? = nil, name: String? = nil) {
        self.candidate = candidate
        self.moment = moment
        self.kind = kind
        self.name = name
    }
}
