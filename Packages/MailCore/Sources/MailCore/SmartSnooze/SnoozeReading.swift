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

/// Which of Apple's models may read an email for smart snooze.
public enum SnoozeReach: Hashable, Sendable {
    /// Only the on-device model, for reading ahead as a conversation opens, which mustn't spend the person's daily
    /// Private Cloud Compute requests on mail nobody snoozes.
    case onDevice
    /// Private Cloud Compute too, when the device can't and the person allows it, for a menu someone opened.
    case anyModel
}

/// A reading, and whether it is the email's for good.
public enum SnoozeReaderResult: Equatable, Sendable {
    /// What the email holds: a model's reading, or the detector's when no model ever will (a declined email, or a
    /// language no model it may use reads).
    case final(SnoozeReading)
    /// The detector's reading for now, because a model couldn't answer this time (still loading, limited, timed out,
    /// out of reach) and may next time. It is shown but not kept.
    case provisional(SnoozeReading)

    public var reading: SnoozeReading {
        switch self {
        case .final(let reading), .provisional(let reading): reading
        }
    }
}

/// Reads an email for smart snooze. MailSense implements it with Apple's data detector and Foundation Models; it
/// never fails, because every way a model can't help ends in the detector's reading or an empty one.
public protocol SnoozeReader: Sendable {
    /// `nil` only when the caller was cancelled.
    func read(_ email: SnoozeContext, reach: SnoozeReach) async -> SnoozeReaderResult?
    /// The detector's reading alone, without a model, which takes milliseconds: for a menu whose model reading
    /// didn't come in time.
    func detected(_ email: SnoozeContext) async -> SnoozeReading
}
