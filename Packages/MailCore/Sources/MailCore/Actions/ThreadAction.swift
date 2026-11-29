public import Foundation

/// A change the user makes to a thread. Each applies to the local store at once and replays to the provider from the
/// outbox (ADR-008); replaying one twice leaves the thread the same.
public enum ThreadAction: Codable, Equatable, Sendable {
    case modifyLabels(add: Set<String>, remove: Set<String>)
    case trash
    case untrash
    /// Deletes the thread's messages that are in Trash for good. Messages anywhere else stay, and nothing undoes it.
    case deleteForever

    public static let archive = modifyLabels(add: [], remove: [SystemLabel.inbox])
    public static let moveToInbox = modifyLabels(add: [SystemLabel.inbox], remove: [SystemLabel.spam])
    public static let reportSpam = modifyLabels(add: [SystemLabel.spam], remove: [SystemLabel.inbox])
    /// Mute: the thread leaves the Inbox, and replies skip it while `MUTED` stays on. Gmail keeps the label; for the
    /// other services the store keeps it on the device (`MailService.mutesOnDevice`).
    public static let mute = modifyLabels(add: [SystemLabel.muted], remove: [SystemLabel.inbox])
    public static let unmute = modifyLabels(add: [SystemLabel.inbox], remove: [SystemLabel.muted])

    public static func markRead(_ read: Bool) -> ThreadAction {
        read
            ? .modifyLabels(add: [], remove: [SystemLabel.unread])
            : .modifyLabels(add: [SystemLabel.unread], remove: [])
    }

    public static func star(_ starred: Bool) -> ThreadAction {
        starred
            ? .modifyLabels(add: [SystemLabel.starred], remove: [])
            : .modifyLabels(add: [], remove: [SystemLabel.starred])
    }

    /// What this action leaves of a thread or message that carries `labels`.
    public enum Outcome: Equatable, Sendable {
        case labeled(Set<String>)
        /// Gone for good.
        case deleted
    }

    /// What a thread (or message) carrying `labels` is after this action. Trash and Spam each hold a thread on its own,
    /// so trashing takes it out of Spam as well as the Inbox, as Gmail does. A thread is deleted forever whole while it
    /// carries Trash, even when some of its messages are elsewhere: the next fetch brings those back.
    public func outcome(for labels: Set<String>) -> Outcome {
        switch self {
        case .modifyLabels(let add, let remove): .labeled(labels.subtracting(remove).union(add))
        case .trash: .labeled(labels.subtracting([SystemLabel.inbox, SystemLabel.spam]).union([SystemLabel.trash]))
        case .untrash: .labeled(labels.subtracting([SystemLabel.trash]))
        case .deleteForever: labels.contains(SystemLabel.trash) ? .deleted : .labeled(labels)
        }
    }

    /// The mute action all of these threads, given by their labels, allow: Mute when none is muted, Unmute when all
    /// are. `nil` for a mix, for none, and for anything in Spam or Trash, where muting means nothing.
    public static func muting(_ threads: [Set<String>]) -> ThreadAction? {
        guard !threads.isEmpty, threads.allSatisfy({ $0.isDisjoint(with: [SystemLabel.spam, SystemLabel.trash]) })
        else { return nil }
        if threads.allSatisfy({ !$0.contains(SystemLabel.muted) }) { return .mute }
        return threads.allSatisfy { $0.contains(SystemLabel.muted) } ? .unmute : nil
    }

    /// This action without any change to `label`, for a provider that doesn't keep it. `nil` when nothing is left.
    public func without(_ label: String) -> ThreadAction? {
        guard case .modifyLabels(let add, let remove) = self else { return self }
        let rest = ThreadAction.modifyLabels(add: add.subtracting([label]), remove: remove.subtracting([label]))
        return rest == .modifyLabels(add: [], remove: []) ? nil : rest
    }

    /// The actions that put back a thread that carried `labels` before this one. Empty when this one changed nothing,
    /// and when it deleted the thread, which nothing brings back.
    public func inverse(given labels: Set<String>) -> [ThreadAction] {
        guard case .labeled(let after) = outcome(for: labels) else { return [] }
        let added = after.subtracting(labels)
        let removed = labels.subtracting(after)
        var actions: [ThreadAction] = []
        if added.contains(SystemLabel.trash) { actions.append(.untrash) }
        if removed.contains(SystemLabel.trash) { actions.append(.trash) }
        let addBack = removed.subtracting([SystemLabel.trash])
        let takeOff = added.subtracting([SystemLabel.trash])
        if !addBack.isEmpty || !takeOff.isEmpty { actions.append(.modifyLabels(add: addBack, remove: takeOff)) }
        return actions
    }
}

/// Gmail's system label IDs, which the domain model uses for every provider.
public enum SystemLabel {
    public static let inbox = "INBOX"
    public static let unread = "UNREAD"
    public static let starred = "STARRED"
    public static let trash = "TRASH"
    public static let spam = "SPAM"
    public static let sent = "SENT"
    public static let draft = "DRAFT"
    /// Set by Gmail's Mute. Unlike the others it is not in `labels.list`, but `threads.modify` and fetched threads
    /// carry it.
    public static let muted = "MUTED"
}

/// One queued action: replayed to the provider in the order it was made, then removed.
public struct OutboxIntent: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var threadID: String
    public var action: ThreadAction
    public var createdAt: Date
    /// The change that queued it, where a device keeps one: the watch's, which it hands over when the owner turns
    /// "Mail Without iPhone" off (ADR-023). `nil` everywhere else. Not part of its coding: the store keeps it beside
    /// the intent, where it can be looked up.
    public var origin: UUID?

    private enum CodingKeys: String, CodingKey {
        case id, threadID, action, createdAt
    }

    public init(id: UUID = UUID(), threadID: String, action: ThreadAction, createdAt: Date, origin: UUID? = nil) {
        self.id = id
        self.threadID = threadID
        self.action = action
        self.createdAt = createdAt
        self.origin = origin
    }
}

/// The persistence the outbox needs. `MailStore` implements it.
public protocol OutboxStore: Sendable {
    /// Applies the intents to the account's local threads and queues them, in one transaction. Returns each thread's
    /// labels from before, for undo; threads that aren't stored are left out and not queued.
    func enqueue(_ intents: [OutboxIntent], account: AccountID) throws -> [String: Set<String>]
    /// The oldest intent not yet sent. The outbox asks again after each one it sends, so a store finds it without
    /// reading the rest of them.
    func nextPendingIntent(for account: AccountID) throws -> OutboxIntent?
    /// Keeps a sent intent applied over fetches that began before `date`, which may not show it yet; the first
    /// fetch to begin after it clears it.
    func markSent(_ id: OutboxIntent.ID, at date: Date) throws
    /// Forgets an intent that won't be sent, such as one whose thread is gone.
    func removeIntent(_ id: OutboxIntent.ID) throws
}
