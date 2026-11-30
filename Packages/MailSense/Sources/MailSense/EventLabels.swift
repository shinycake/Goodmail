import Foundation
import FoundationModels
import MailCore

/// What the model says each numbered time in an email is. Every time gets a kind, so the model weighs each one
/// rather than picking whichever comes first, and the kinds that aren't events give it somewhere to put a delivery or
/// a sale. Its fields come in the order the model writes them: what happens, then whether it's the reader's, then a
/// name.
@Generable(description: "What happens at each numbered date in the email, in the list's order")
struct EventLabels {
    @Generable
    enum Kind {
        case meeting, call, appointment, reservation, trip, socialPlan, classOrTalk, performanceOrGame, deadline
        case delivery, saleOrOffer, accountOrBilling, alreadyHappened, other
    }

    @Generable
    struct Label {
        @Guide(description: "The number of the date in the list", .range(1...EventPrompt.most))
        var date: Int
        @Guide(description: "What happens at this date")
        var kind: Kind
        @Guide(
            description:
                "Whether the person reading the email will attend or take part in it, or must finish something by then"
        )
        var forReader: Bool
        @Guide(
            description:
                "A calendar title of two to six words in the email's language, without a date or time, such as "
                + "\"Dinner with Maya\" or \"Dentist\"")
        var title: String
    }

    @Guide(.maximumCount(EventPrompt.most))
    var labels: [Label]

    /// The times the model says are the reader's events, in the email's order, named when the name is usable: a name
    /// with a digit in it may carry a date or time the event's own doesn't say ("Call at 3"), so the subject names it.
    func events(among count: Int) -> [NamedEvent] {
        var seen: Set<Int> = []
        return labels.compactMap { label in
            let index = label.date - 1
            guard (0..<count).contains(index), label.kind.isEvent, label.forReader, seen.insert(index).inserted
            else { return nil }
            var title = label.title.trimmingCharacters(in: .whitespacesAndNewlines)
            // A title starts as a calendar's do, with a capital, which the model sometimes leaves off.
            if let first = title.first { title = first.uppercased() + title.dropFirst() }
            let usable = !title.isEmpty && title.count <= 50 && !title.contains(where: \.isNumber)
            return NamedEvent(time: index, title: usable ? title : nil)
        }
        .sorted { $0.time < $1.time }
    }
}

extension EventLabels.Kind {
    /// Whether something happens then that belongs in a calendar.
    var isEvent: Bool {
        switch self {
        case .meeting, .call, .appointment, .reservation, .trip, .socialPlan, .classOrTalk, .performanceOrGame,
            .deadline:
            true
        case .delivery, .saleOrOffer, .accountOrBilling, .alreadyHappened, .other: false
        }
    }
}
