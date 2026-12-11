public import Foundation

/// Groups the Inbox's conversations into the batch actions it offers (ADR-058). A conversation joins only the first
/// kind it fits, in the order of `order`; a kind is offered once any conversation fits it, a pile once two do; at
/// most `limit` are offered, codes first, then the biggest.
///
/// Nothing the reader keeps in view joins: pinned, starred, a VIP's, awaiting a reply, back from snooze, or put aside
/// from a suggestion before (`Triaged.isKept`). Nor does a conversation the reader wrote in, one a person sent, or one
/// Apple's model says still needs them. Apple's model only ever adds to what Archive takes: Delete is offered for
/// codes and Gmail's month-old promotions alone, which the rules find, so an email that talks the model round gets no
/// further than a suggestion to archive it.
public enum InboxSuggestions {
    /// One Inbox conversation, with what is known of it.
    public struct Triaged: Sendable {
        public let thread: ThreadSummary
        /// `nil` until the rules have read its latest message, at its current date.
        public let triage: Triage?
        /// Whether the reader keeps it in view, or put it aside from a suggestion.
        public let isKept: Bool

        public init(thread: ThreadSummary, triage: Triage?, isKept: Bool = false) {
            self.thread = thread
            self.triage = triage
            self.isKept = isKept
        }
    }

    /// The most suggestions offered at once.
    public static let limit = 3
    /// How many of the Inbox's newest conversations are read and grouped: older mail the reader has let be.
    public static let reach = 300

    public static func suggest(from triaged: [Triaged], now: Date, limit: Int = limit) -> [InboxSuggestion] {
        var left = triaged.compactMap { item -> Member? in
            guard let triage = item.triage, !item.isKept, Self.isOpen(item.thread, triage) else { return nil }
            return Member(thread: item.thread, triage: triage, now: now)
        }
        var found: [InboxSuggestion] = []
        for kind in Self.order {
            let taken = left.compactMap { member in kind.chooser(of: member).map { (member, $0) } }
            let groups =
                if case .pile = kind {
                    Dictionary(grouping: taken) { $0.0.thread.sender.address.lowercased() }
                        .map { (InboxSuggestion.Kind.sender($0.key), $0.value) }
                } else {
                    [(kind.suggestionKind, taken)]
                }
            for case (let suggested?, let members) in groups where members.count >= kind.minimum {
                found.append(
                    InboxSuggestion(
                        kind: suggested, members: members.map(\.0.thread).sorted { $0.date > $1.date },
                        chooser: members.contains { $0.1 == .appleIntelligence } ? .appleIntelligence : .rules,
                        canUnsubscribe: members.contains { $0.0.triage.facts.origin != .personal }))
                let ids = Set(members.map(\.0.thread.id))
                left.removeAll { ids.contains($0.thread.id) }
            }
        }
        return Array(found.sorted(by: Self.leads).prefix(limit))
    }

    /// Codes lead, since they're the surest; then the biggest; then in `order`; then piles with the newest mail, then
    /// by address, so the same mail always offers the same.
    private static func leads(_ one: InboxSuggestion, _ other: InboxSuggestion) -> Bool {
        let (oneCodes, otherCodes) = (one.kind == .signInCodes, other.kind == .signInCodes)
        if oneCodes != otherCodes { return oneCodes }
        if one.members.count != other.members.count { return one.members.count > other.members.count }
        if Self.rank(one.kind) != Self.rank(other.kind) { return Self.rank(one.kind) < Self.rank(other.kind) }
        let (oneNewest, otherNewest) = (
            one.members.first?.date ?? .distantPast, other.members.first?.date ?? .distantPast
        )
        if oneNewest != otherNewest { return oneNewest > otherNewest }
        if case .sender(let oneAddress) = one.kind, case .sender(let otherAddress) = other.kind {
            return oneAddress < otherAddress
        }
        return false
    }

    private static func rank(_ kind: InboxSuggestion.Kind) -> Int {
        order.firstIndex { $0.suggestionKind == kind } ?? order.count
    }

    /// Whether anything about the conversation keeps it out of every suggestion: the reader starred it or wrote in
    /// it, or Apple's model says it still needs them.
    private static func isOpen(_ thread: ThreadSummary, _ triage: Triage) -> Bool {
        guard !thread.labelIDs.contains(SystemLabel.starred), !triage.facts.readerWrote else { return false }
        if case .answered(_, .needsReader) = triage.reading { return false }
        return true
    }

    /// A conversation that may still join a suggestion, and how old it is.
    struct Member {
        let thread: ThreadSummary
        let triage: Triage
        let now: Date

        /// How long ago its latest message came.
        var age: TimeInterval { now.timeIntervalSince(thread.date) }

        var modelKind: Triage.Kind? {
            if case .answered(let kind, _) = triage.reading { kind } else { nil }
        }

        /// Whether the model read it as a mailing list's, a shop's or a service's.
        var modelReadsAsBulk: Bool {
            modelKind.map { [.newsletter, .promotion, .notification].contains($0) } ?? false
        }

        /// Who says it's a mailing list's: the model, when it read it, or else its unsubscribe link. The model may
        /// say no to a link, as for a receipt or a person's mail through a list service.
        var bulkChooser: InboxSuggestion.Chooser? {
            if modelKind != nil { return modelReadsAsBulk ? .appleIntelligence : nil }
            return triage.facts.origin == .bulk ? .rules : nil
        }

        /// Who says a machine sent it, a list's, a shop's or a service's: the model when it read it, or else its
        /// unsubscribe link or its sender's address.
        var machineChooser: InboxSuggestion.Chooser? {
            guard triage.facts.isFromAMachine else { return nil }
            guard let modelKind else { return .rules }
            return Self.machineKinds.contains(modelKind) ? .appleIntelligence : nil
        }

        /// What the model may call mail for it to count as a machine's.
        private static let machineKinds: Set<Triage.Kind> = [
            .newsletter, .promotion, .notification, .receipt, .shipping, .signInCode,
        ]

        func carries(_ category: InboxCategory) -> Bool { thread.labelIDs.contains(category.labelID) }
    }

    // MARK: - Kinds

    private static let hour: TimeInterval = 3600
    private static let day: TimeInterval = 24 * hour

    /// What each kind takes, in the order a conversation is offered to them.
    enum Rule: CaseIterable {
        case codes, bookings, deliveries, receipts, stalePromotions, promotions, social, notifications, newsletters
        case unopened, pile

        /// The suggestion it makes; `nil` for a pile, which is named by its sender.
        var suggestionKind: InboxSuggestion.Kind? {
            switch self {
            case .codes: .signInCodes
            case .bookings: .pastBookings
            case .deliveries: .deliveries
            case .receipts: .receipts
            case .stalePromotions: .stalePromotions
            case .promotions: .promotions
            case .social: .social
            case .notifications: .notifications
            case .newsletters: .newsletters
            case .unopened: .unopened
            case .pile: nil
            }
        }

        /// The fewest conversations worth a suggestion: one is enough for a kind, as the Inbox always offers what it
        /// can (Idan, 2026-12-11); a sender's pile takes two, as one is no pile.
        var minimum: Int {
            switch self {
            case .pile: 2
            default: 1
            }
        }

        /// Who chose `member` for this kind, or `nil` when it doesn't fit.
        func chooser(of member: Member) -> InboxSuggestion.Chooser? {
            let (facts, read, age) = (member.triage.facts, !member.thread.isUnread, member.age)
            switch self {
            case .codes:
                // The model may only say it's something else, as a booking or an order, never make it a code.
                let modelAgrees = member.modelKind.map { [.signInCode, .notification].contains($0) } ?? true
                return facts.hasCode && modelAgrees && age >= hour ? .rules : nil
            case .bookings:
                return facts.bookingEnds.map { $0 <= member.now - day } == true ? .rules : nil
            case .deliveries:
                guard age >= day else { return nil }
                if member.triage.reading == .answered(.shipping, .finished) { return .appleIntelligence }
                // By the subject only from a machine: a friend's "flowers delivered?" is theirs to answer.
                let modelAllows = member.modelKind.map { [.shipping, .notification].contains($0) } ?? true
                return facts.subjectSays == .delivered && facts.isFromAMachine && modelAllows ? .rules : nil
            case .receipts:
                guard read, age >= day else { return nil }
                if member.modelKind == .receipt { return .appleIntelligence }
                let modelAllows = member.modelKind.map { [.receipt, .notification].contains($0) } ?? true
                return facts.subjectSays == .receipt && facts.isFromAMachine && facts.origin != .booking
                    && modelAllows ? .rules : nil
            case .stalePromotions:
                // Only Gmail's own label on a machine's mail, so a Delete never rests on the model's word.
                return age >= 30 * day && member.carries(.promotions) && facts.isFromAMachine
                    && (member.modelKind == nil || member.modelReadsAsBulk) ? .rules : nil
            case .promotions:
                guard age >= 3 * day else { return nil }
                if member.modelKind == .promotion { return .appleIntelligence }
                return member.carries(.promotions) && facts.isFromAMachine
                    && (member.modelKind == nil || member.modelReadsAsBulk) ? .rules : nil
            case .social:
                return age >= day && member.carries(.social) && facts.isFromAMachine && member.modelKind != .personal
                    ? .rules : nil
            case .notifications:
                guard read, age >= day else { return nil }
                if member.modelKind == .notification { return .appleIntelligence }
                // A list's mail waits for the newsletters, whose name says more.
                guard member.modelKind == nil, facts.origin != .bulk else { return nil }
                return facts.isAutomated ? .rules : nil
            case .newsletters:
                // A list's invoice or a shop's delivery notice is no newsletter, though it carries the same link,
                // unless the model read it as one.
                let subjectSaysOtherwise = member.modelKind == nil && facts.subjectSays != nil
                return read && age >= day && !subjectSaysOtherwise ? member.bulkChooser : nil
            case .unopened:
                return !read && age >= 7 * day ? member.machineChooser : nil
            case .pile:
                return age >= day ? member.machineChooser : nil
            }
        }
    }

    static let order = Rule.allCases
}
