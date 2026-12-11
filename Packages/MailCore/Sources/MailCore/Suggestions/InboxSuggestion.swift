import Foundation

/// A batch action the Inbox offers on mail the reader is done with, as "Archive 12 newsletters": what it takes, the
/// conversations it takes, and whether Apple's model had a hand in choosing them (ADR-058).
public struct InboxSuggestion: Identifiable, Equatable, Sendable {
    /// What the conversations have in common, which names the suggestion and keeps it the same one as mail comes and
    /// goes.
    public enum Kind: Hashable, Sendable {
        /// One-time codes, which stop working within minutes.
        case signInCodes
        /// Flights, stays, tables and tickets that are over.
        case pastBookings
        /// Shipping updates for parcels that came.
        case deliveries
        case receipts
        /// Gmail's promotions more than a month old, offered for Delete: the rules found them, not the model.
        case stalePromotions
        /// Promotions more than three days old.
        case promotions
        /// Gmail's social updates more than a day old.
        case social
        /// Services' notices the reader read: alerts, updates, account and security mail.
        case notifications
        /// Mailing lists' mail the reader read.
        case newsletters
        /// Lists' and services' mail left unopened for over a week.
        case unopened
        /// A pile from one mailing list or service, by its address.
        case sender(String)
    }

    /// What the suggestion can do to its conversations. The reader picks one in the review, which opens on the one
    /// suggested (`action`).
    public enum Action: Hashable, Sendable, CaseIterable {
        case archive
        case delete
        case markRead
        /// Leaves the sender's mailing list, then archives: for a pile from one sender.
        case unsubscribeAndArchive

        /// What it does to each conversation; leaving the list is asked of the list on top of it.
        public var threadAction: ThreadAction {
            switch self {
            case .archive, .unsubscribeAndArchive: .archive
            case .delete: .trash
            case .markRead: .markRead(true)
            }
        }
    }

    /// Who chose the conversations.
    public enum Chooser: Hashable, Sendable {
        /// Rules alone, as for Hebrew mail or with Apple Intelligence off.
        case rules
        /// Apple's model read at least one of them and agreed.
        case appleIntelligence
    }

    public var id: Kind { kind }
    public let kind: Kind
    /// Newest first.
    public let members: [ThreadSummary]
    public let chooser: Chooser
    /// Whether the sender's mailing list can be left from its mail: a pile whose mail carries an unsubscribe link.
    public let canUnsubscribe: Bool

    public init(kind: Kind, members: [ThreadSummary], chooser: Chooser, canUnsubscribe: Bool = false) {
        self.kind = kind
        self.members = members
        self.chooser = chooser
        self.canUnsubscribe = canUnsubscribe
    }

    /// The action suggested. Apple's model never makes it Delete: only codes and Gmail's month-old promotions, which
    /// the rules find, suggest it.
    public var action: Action {
        switch kind {
        case .signInCodes, .stalePromotions: .delete
        case .pastBookings, .deliveries, .receipts, .promotions, .social, .notifications, .newsletters, .unopened,
            .sender:
            .archive
        }
    }

    /// What the reader can pick instead, the suggested one first. Mark as Read only while one is unread, and
    /// Unsubscribe only for one sender's pile that names a way off their list.
    public var actions: [Action] {
        var actions: [Action] = [action]
        if case .sender = kind, canUnsubscribe { actions.append(.unsubscribeAndArchive) }
        actions += [.archive, .delete]
        if members.contains(where: \.isUnread) { actions.append(.markRead) }
        var seen: Set<Action> = []
        return actions.filter { seen.insert($0).inserted }
    }

    /// The names of the senders with the most conversations in it, most first, at most `limit`, and how many others
    /// there are.
    public func leadingSenders(limit: Int = 2) -> (names: [String], others: Int) {
        // By name, so one company writing from two addresses is named once.
        var counts: [String: (name: String, count: Int, newest: Date)] = [:]
        for thread in members {
            let name = thread.sender.displayName
            let seen = counts[name.lowercased()]
            counts[name.lowercased()] = (
                seen?.name ?? name, (seen?.count ?? 0) + 1, max(seen?.newest ?? thread.date, thread.date)
            )
        }
        let ranked = counts.values.sorted { ($0.count, $0.newest) > ($1.count, $1.newest) }
        return (ranked.prefix(limit).map(\.name), max(0, ranked.count - limit))
    }
}
