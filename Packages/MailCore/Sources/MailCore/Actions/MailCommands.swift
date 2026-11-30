public import Foundation

/// The only way to change mail (ADR-011). Applies an action locally at once, queues it for the provider, and returns
/// how to undo it.
///
/// An actor, so a command's reads and writes never interleave with another's and never run on the main actor: a
/// write can wait out another process's lock on the database (ADR-002).
public actor MailCommands {
    /// Everything the commands change.
    public typealias Store = OutboxStore & OutgoingStore & SnoozeStore & PinStore & AddedEventStore

    /// What undoes one `perform`, `snooze` or `pin`: per account, the actions that put each thread back, each
    /// snoozed thread's snooze from before (`nil` for none), and each pinned or unpinned thread's pin from before.
    public struct Undo: Equatable, Sendable {
        public var intents: [AccountID: [OutboxIntent]]
        public var snoozes: [ThreadSummary.ID: SnoozeState?]
        public var pins: [ThreadSummary.ID: Bool]

        public init(
            intents: [AccountID: [OutboxIntent]] = [:], snoozes: [ThreadSummary.ID: SnoozeState?] = [:],
            pins: [ThreadSummary.ID: Bool] = [:]
        ) {
            self.intents = intents
            self.snoozes = snoozes
            self.pins = pins
        }

        public var isEmpty: Bool { intents.values.allSatisfy(\.isEmpty) && snoozes.isEmpty && pins.isEmpty }
    }

    private let store: any Store
    private let replay: @Sendable (AccountID) -> Void
    private let deliver: @Sendable (AccountID, Date) -> Void
    private let now: @Sendable () -> Date

    /// `replay` is asked to drain an account's outbox after each change; `deliver` to send its queued messages
    /// once the given date passes.
    public init(
        store: any Store,
        replay: @escaping @Sendable (AccountID) -> Void,
        deliver: @escaping @Sendable (AccountID, Date) -> Void = { _, _ in },
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.store = store
        self.replay = replay
        self.deliver = deliver
        self.now = now
    }

    /// Queues `draft` to send once `delay` passes; until then `cancelSend` takes it back.
    public func send(_ draft: Draft, after delay: Duration) throws {
        let sendAt = now().addingTimeInterval(Double(delay.components.seconds))
        try store.enqueue(OutgoingMessage(draft: draft, sendAt: sendAt))
        deliver(draft.accountID, sendAt)
    }

    /// Queues `draft` to send at `date`. It waits, listed under Scheduled, until then; `cancelSend` takes it back.
    public func schedule(_ draft: Draft, at date: Date) throws {
        try store.enqueue(OutgoingMessage(draft: draft, purpose: .scheduledSend, sendAt: date))
        deliver(draft.accountID, date)
    }

    /// Takes a scheduled message out of the queue and keeps it in the provider's Drafts instead.
    /// One write turns it into a draft save, so a failure can't leave it in neither place.
    public func unschedule(_ id: Draft.ID) throws {
        let date = now()
        guard let message = try store.requeue(id, as: .saveDraft, at: date) else { return }
        deliver(message.draft.accountID, date)
    }

    /// Takes back a queued message that hasn't gone yet, returning its draft to edit. `nil` once it has gone.
    public func cancelSend(_ id: Draft.ID) throws -> Draft? {
        try store.cancel(id)?.draft
    }

    /// Saves `draft` with the provider, replacing the copy it was opened from.
    public func saveDraft(_ draft: Draft) throws {
        try enqueueNow(draft, purpose: .saveDraft)
    }

    /// Keeps `draft` on the device now, and with the provider once `wait` passes since the first of the saves
    /// still waiting: what autosave calls as the writer types.
    public func autosave(_ draft: Draft, after wait: Duration) throws {
        let message = OutgoingMessage.autosave(draft, after: wait, at: now())
        try store.enqueueSave(message)
        deliver(draft.accountID, message.sendAt)
    }

    /// Removes the provider's copy of a draft: the one it was opened from, or the one autosave left. It takes the
    /// place of a save still waiting, so nothing is saved after.
    public func deleteDraft(_ draft: Draft) throws {
        try enqueueNow(draft, purpose: .deleteDraft)
    }

    /// Tries a message that failed again, now, for the same purpose.
    public func retrySend(_ message: OutgoingMessage) throws {
        try store.remove(message.id)
        try enqueueNow(message.draft, purpose: message.purpose)
    }

    private func enqueueNow(_ draft: Draft, purpose: OutgoingMessage.Purpose) throws {
        let date = now()
        try store.enqueue(OutgoingMessage(draft: draft, purpose: purpose, sendAt: date))
        deliver(draft.accountID, date)
    }

    /// Forgets a message that failed to send.
    public func discardSend(_ id: Draft.ID) throws {
        try store.remove(id)
    }

    /// Applies `action` to `threads` at once and queues it for each account's provider, the intents marked with
    /// `origin`, the change that made them, where the device keeps one (`OutboxIntent.origin`).
    @discardableResult
    public func perform(_ action: ThreadAction, on threads: [ThreadSummary.ID], origin: UUID? = nil) throws -> Undo {
        var undo = Undo(intents: [:])
        for (account, ids) in Dictionary(grouping: threads, by: \.accountID) {
            let date = now()
            let intents = ids.map {
                OutboxIntent(threadID: $0.threadID, action: action, createdAt: date, origin: origin)
            }
            let before = try store.enqueue(intents, account: account)
            undo.intents[account] = ids.flatMap { id in
                before[id.threadID].map { labels in
                    action.inverse(given: labels).map {
                        OutboxIntent(threadID: id.threadID, action: $0, createdAt: date)
                    }
                } ?? []
            }
            replay(account)
        }
        return undo
    }

    /// Takes the threads out of the Inbox until `date`, when `wakeSnoozed` puts them back.
    @discardableResult
    public func snooze(_ threads: [ThreadSummary.ID], until date: Date) throws -> Undo {
        let before = try store.snoozes(of: threads)
        var undo = try perform(.archive, on: threads)
        undo.snoozes = Dictionary(uniqueKeysWithValues: threads.map { ($0, before[$0]) })
        try store.setSnoozes(
            Dictionary(uniqueKeysWithValues: threads.map { ($0, .asleep(until: date, keeper: .thisDevice)) }))
        return undo
    }

    /// Puts snoozed threads back in the Inbox now and ends their snooze; undo snoozes them again.
    @discardableResult
    public func unsnooze(_ threads: [ThreadSummary.ID]) throws -> Undo {
        let before = try store.snoozes(of: threads)
        var undo = try perform(.moveToInbox, on: threads)
        undo.snoozes = Dictionary(uniqueKeysWithValues: threads.map { ($0, before[$0]) })
        try store.setSnoozes(Dictionary(uniqueKeysWithValues: threads.map { ($0, nil) }))
        return undo
    }

    /// Pins the threads to the top of their lists, or with `pinned` false unpins them. No service has pins: the
    /// reader's devices share them (ADR-037), so nothing is queued for the provider. Threads already as asked are left out of the undo.
    @discardableResult
    public func pin(_ threads: [ThreadSummary.ID], _ pinned: Bool) throws -> Undo {
        let before = try store.pins(among: threads)
        let changed = threads.filter { before.contains($0) != pinned }
        try store.setPins(Dictionary(changed.map { ($0, pinned) }, uniquingKeysWith: { $1 }))
        return Undo(pins: Dictionary(changed.map { ($0, !pinned) }, uniquingKeysWith: { $1 }))
    }

    /// Keeps that the reader added `event` to their calendar from `thread`'s chip, so the chip shows it's there. Like
    /// a pin, no service has it: the reader's devices share it (ADR-056), so nothing is queued for the provider.
    public func added(_ event: AddedEvent, to thread: ThreadSummary.ID) throws {
        try store.add(event, to: thread, now: now())
    }

    /// Puts back in the Inbox, unread, every thread whose snooze is over, then forgets snoozes that are done.
    /// Returns the threads it woke.
    @discardableResult
    public func wakeSnoozed() throws -> [ThreadSummary.ID] {
        let date = now()
        try store.pruneSnoozes(at: date)
        let due = try store.dueSnoozes(by: date)
        guard !due.isEmpty else { return [] }
        try perform(.modifyLabels(add: [SystemLabel.inbox, SystemLabel.unread], remove: []), on: due)
        try store.setSnoozes(Dictionary(uniqueKeysWithValues: due.map { ($0, .woke(at: date)) }))
        return due
    }

    /// Puts the labels back before the snoozes, so a snooze restored as asleep never meets its thread still in the
    /// Inbox, which would end it.
    public func undo(_ undo: Undo) throws {
        for (account, intents) in undo.intents where !intents.isEmpty {
            let date = now()
            _ = try store.enqueue(
                intents.map { OutboxIntent(threadID: $0.threadID, action: $0.action, createdAt: date) },
                account: account)
            replay(account)
        }
        if !undo.snoozes.isEmpty { try store.setSnoozes(undo.snoozes) }
        if !undo.pins.isEmpty { try store.setPins(undo.pins) }
    }
}

/// Sends one account's queued intents to its provider, oldest first. One per account, so its drains never overlap.
public actor Outbox {
    public nonisolated let accountID: AccountID
    /// The account's provider, read as each drain begins, so a new sign-in serves the queue from then on.
    private let provider: @Sendable () throws -> any MailProvider
    private let store: any OutboxStore & SyncStore
    private let now: @Sendable () -> Date
    /// Whether a drain runs. Only `flush` and `stopDraining` change it.
    private var state = State.idle

    private enum State {
        case idle
        /// The drain in progress, which every caller shares.
        case draining(Task<Void, any Error>)
        /// `stopDraining` ended the outbox: nothing drains any more.
        case stopped
    }

    public init(
        accountID: AccountID,
        provider: @escaping @Sendable () throws -> any MailProvider,
        store: any OutboxStore & SyncStore,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.accountID = accountID
        self.provider = provider
        self.store = store
        self.now = now
    }

    public init(
        accountID: AccountID,
        provider: any MailProvider,
        store: any OutboxStore & SyncStore,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.init(accountID: accountID, provider: { provider }, store: store, now: now)
    }

    /// Sends everything queued. A thread that is gone, or an intent the provider refuses, drops it and takes the
    /// thread as the provider has it; any other failure stops the drain, leaving the rest queued for the next call.
    /// Concurrent callers share the drain in progress, which runs on for the others when one of them is cancelled.
    /// After `stopDraining`, it throws `CancellationError` and sends nothing.
    public func flush() async throws {
        switch state {
        case .draining(let running):
            return try await running.value
        case .stopped:
            throw CancellationError()
        case .idle:
            let task = Task { try await drain() }
            state = .draining(task)
            defer { if case .draining(let current) = state, current == task { state = .idle } }
            try await task.value
        }
    }

    /// Ends the outbox, as the watch's ends when the owner turns "Mail Without iPhone" off (ADR-023): cancels the
    /// drain in progress, which cancels the provider call under way and stops before the next intent, and refuses
    /// every later one. What is still queued stays queued; an intent whose call was cut short may have reached the
    /// provider anyway, as after a lost connection.
    public func stopDraining() {
        if case .draining(let running) = state { running.cancel() }
        state = .stopped
    }

    private func drain() async throws {
        let provider = try self.provider()
        // Re-read after each send: intents queued meanwhile go out in the same drain. Only `stopDraining` cancels it.
        // Only the next one is read: reading every pending intent for each one sent made a long queue, as after
        // marking a whole mailbox read, cost the square of its length.
        while let intent = try store.nextPendingIntent(for: accountID) {
            try Task.checkCancellation()
            do {
                try await provider.perform(intent.action, onThread: intent.threadID)
                try store.markSent(intent.id, at: now())
            } catch ProviderError.notFound, ProviderError.rejected {
                // Deleted on the server, or refused for good: sending it again changes nothing (ADR-008).
                try await drop(intent, from: provider)
            }
        }
    }

    /// Forgets the intent and undoes it locally by storing the thread as the provider has it, gone or not. No sync
    /// would: the provider didn't change the thread, so it's never listed as changed. Fetches first, so a failure
    /// leaves the intent queued; then forgets it before storing, so the fetch isn't overlaid with it again.
    private func drop(_ intent: OutboxIntent, from provider: any MailProvider) async throws {
        let fetchedAt = now()
        let fetch = try await provider.threads(withIDs: [intent.threadID])
        try store.removeIntent(intent.id)
        try store.apply(
            StoreChanges(accountID: accountID, upserts: fetch.found, deletions: fetch.missing, fetchedAt: fetchedAt))
    }
}
