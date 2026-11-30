public import Foundation

/// A date an email mentions, as Apple's data detector found it: the only dates smart snooze ever offers times
/// around, so a model labelling them can't make one up.
public struct SnoozeCandidate: Equatable, Sendable {
    /// When it starts. For an all-day event, the start of its first day.
    public var start: Date
    /// When it ends, when the email says. For an all-day event, the start of the day after its last day.
    public var end: Date?
    public var isAllDay: Bool
    /// The words around the date in the email, which a model reads to tell what happens then.
    public var excerpt: String

    public init(start: Date, end: Date? = nil, isAllDay: Bool = false, excerpt: String) {
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.excerpt = excerpt
    }
}
