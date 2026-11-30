/// What smart snooze made of one email: the dates in it and the ones worth coming back to. It holds no times, so a
/// reading made earlier gives the right times whenever a menu opens (`SmartSnoozeRules`).
public struct SnoozeReading: Equatable, Sendable {
    /// Who chose the picks.
    public enum Source: Equatable, Sendable {
        /// Apple's on-device model.
        case onDevice
        /// Apple's model on Private Cloud Compute.
        case privateCloud
        /// No model could read the email, so each date the detector found comes back before it.
        case detectorOnly
    }

    public var candidates: [SnoozeCandidate]
    /// In the order the reader would most want them.
    public var picks: [SnoozePick]
    public var source: Source

    public init(candidates: [SnoozeCandidate], picks: [SnoozePick], source: Source) {
        self.candidates = candidates
        self.picks = picks
        self.source = source
    }

    /// The reading without a model: back before each date, soonest first.
    public static func detected(_ candidates: [SnoozeCandidate]) -> SnoozeReading {
        let soonest = candidates.indices.sorted { candidates[$0].start < candidates[$1].start }
        return SnoozeReading(
            candidates: candidates, picks: soonest.map { SnoozePick(candidate: $0, moment: .before) },
            source: .detectorOnly)
    }

    /// An email with nothing to come back for.
    public static let empty = SnoozeReading(candidates: [], picks: [], source: .detectorOnly)
}

/// Reads an email for smart snooze. MailSense implements it with Apple's data detector and Foundation Models; it
/// never fails, because every way a model can't help ends in the detector's reading or an empty one.
public protocol SnoozeReader: Sendable {
    /// `nil` only when the caller was cancelled.
    func read(_ email: SnoozeContext) async -> SnoozeReading?
}
