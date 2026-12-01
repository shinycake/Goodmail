public import Foundation

/// A snooze time drawn from an email: when, how it stands to the date it came from, and what that date is.
public struct SmartSnoozeChoice: Equatable, Sendable {
    /// How the time stands to the date in the email, which its title says.
    public enum Relation: Equatable, Sendable {
        /// The morning of the day before.
        case dayBefore
        /// A couple of hours before.
        case hoursBefore
        /// When it starts, or the morning of an all-day date.
        case at
        /// An hour after it ends.
        case after
        /// The morning after an all-day date, or after something that ends late at night.
        case dayAfter
    }

    public var date: Date
    public var relation: Relation
    /// When the date in the email starts, for a title without a name.
    public var event: Date
    public var kind: SnoozePick.Kind?
    public var name: String?

    public init(
        date: Date, relation: Relation, event: Date, kind: SnoozePick.Kind? = nil, name: String? = nil
    ) {
        self.date = date
        self.relation = relation
        self.event = event
        self.kind = kind
        self.name = name
    }
}
