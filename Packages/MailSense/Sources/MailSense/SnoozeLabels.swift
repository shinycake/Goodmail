import Foundation
import FoundationModels
import MailCore

/// What the model answers about an email's numbered dates: the ones worth coming back to, most wanted first. Its
/// fields come in the order the model writes them, so it decides what a date is before when to come back.
@Generable(description: "The dates in the email the person would want the email back around, most important first")
struct SnoozeLabels {
    @Generable
    enum Kind {
        case travel, meeting, appointment, deadline, delivery, event
    }

    @Generable
    enum Moment {
        /// To get ready for it.
        case before
        /// When it starts.
        case at
        /// Once it's over, to follow up.
        case after
    }

    @Generable
    struct Pick {
        @Guide(description: "The number of the date in the list", .range(1...SnoozeCandidates.most))
        var date: Int
        var kind: Kind
        @Guide(description: "When the person would want the email back: before it to get ready, at it, or after it")
        var moment: Moment
        @Guide(
            description:
                "A short phrase naming what happens, without a date, such as \"flight to Rome\" or \"design review\"")
        var name: String
    }

    @Guide(description: "Empty when no date matters", .maximumCount(3))
    var picks: [Pick]

    /// The picks as smart snooze keeps them, without those of dates not on the list. A name with a number in it is
    /// left out: beside a suggested time, a date or time in its name ("deadline: March 1", which an email can talk
    /// the model into) would say something the time doesn't.
    func snoozePicks(of candidates: [SnoozeCandidate], namesInAppLanguage: Bool) -> [SnoozePick] {
        picks.compactMap { pick in
            let index = pick.date - 1
            guard candidates.indices.contains(index) else { return nil }
            let name = pick.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return SnoozePick(
                candidate: index, moment: pick.moment.snooze, kind: pick.kind.snooze,
                name: namesInAppLanguage && !name.isEmpty && name.count <= 40 && !name.contains(where: \.isNumber)
                    ? name : nil)
        }
    }
}

extension SnoozeLabels.Kind {
    var snooze: SnoozePick.Kind {
        switch self {
        case .travel: .travel
        case .meeting: .meeting
        case .appointment: .appointment
        case .deadline: .deadline
        case .delivery: .delivery
        case .event: .event
        }
    }
}

extension SnoozeLabels.Moment {
    var snooze: SnoozePick.Moment {
        switch self {
        case .before: .before
        case .at: .at
        case .after: .after
        }
    }
}
