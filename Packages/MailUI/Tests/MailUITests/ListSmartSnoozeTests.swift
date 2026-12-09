import Foundation
import MailCore
import MailCoreTesting
import Synchronization
import Testing

@testable import MailUI

/// Snoozing from a list's row, by its menu or a swipe, suggests the times its email holds, as the open conversation
/// does, though the list holds only summaries.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ListSmartSnoozeTests {
    private typealias SlowModelReader = SmartSnoozeTests.SlowModelReader

    /// Reads every email as one event in two days, picked by a model, and remembers which emails it read.
    private final class EventReader: SnoozeReader {
        static let reading = SnoozeReading(
            candidates: [SnoozeCandidate(start: .now.addingTimeInterval(2 * 86_400), excerpt: "Festival of Lights")],
            picks: [SnoozePick(candidate: 0, moment: .before, kind: .event)], source: .onDevice)

        private let asked = Mutex<[SnoozeContext.Key]>([])
        var keys: [SnoozeContext.Key] { asked.withLock { $0 } }

        func read(_ email: SnoozeContext, reach: SnoozeReach) async -> SnoozeReaderResult? {
            asked.withLock { $0.append(email.key) }
            return .final(Self.reading)
        }

        func detected(_ email: SnoozeContext) async -> SnoozeReading { .empty }
    }

    private struct Unreachable: Error {}

    private let thread = ThreadSummary.ID(accountID: AccountID(rawValue: "a1"), threadID: "t")

    private func message(_ id: String, minutes: Double) -> Message {
        Message(
            id: Message.ID(accountID: thread.accountID, messageID: id), threadID: thread.threadID,
            from: Contact(name: "Mozart's", address: "festival@example.com"), subject: "Confirmation",
            date: Date(timeIntervalSince1970: 1_800_000_000 + minutes * 60),
            body: MessageBody(plain: "Wednesday, December 2 at 8:30 PM"))
    }

    /// A list whose waits are measured on `clock`, which stands still unless the test moves it.
    private func list(
        _ reader: some SnoozeReader, clock: ManualClock = ManualClock(),
        messages: @escaping @Sendable (ThreadSummary.ID) async throws -> [Message]
    ) -> ListSmartSnooze {
        ListSmartSnooze(
            snooze: SmartSnooze(advisor: SmartSnoozeAdvisor(reader: reader), clock: clock), messages: messages)
    }

    /// Messages that never come: the load waits until it is stopped.
    @Sendable private static func neverLoads(_ thread: ThreadSummary.ID) async throws -> [Message] {
        try await Gate().opened()
        return []
    }

    /// What the row's menu shows, waiting at most `limit`.
    private func menuReading(_ offer: SmartSnoozeOffer, within limit: Duration) async -> SnoozeReading? {
        switch offer.open() {
        case .ready(let reading): reading
        case .reading(let read): await read(limit)
        }
    }

    /// How the row's menu waits for its reading, `nil` when it has one at once.
    private func waiting(_ offer: SmartSnoozeOffer) -> (@Sendable (Duration) async -> SnoozeReading?)? {
        guard case .reading(let read) = offer.open() else { return nil }
        return read
    }

    @Test func aRowsMenuReadsTheConversationsLatestEmail() async throws {
        let reader = EventReader()
        let messages = [message("old", minutes: 1), message("new", minutes: 2)]
        let offer = try #require(list(reader) { _ in messages }.offer(for: thread))
        #expect(await menuReading(offer, within: .seconds(10)) == EventReader.reading)
        #expect(reader.keys.map(\.message.messageID) == ["new"])
    }

    @Test func aRowWhoseMessagesCantBeLoadedSuggestsNothing() async throws {
        let offer = try #require(list(EventReader()) { _ in throw Unreachable() }.offer(for: thread))
        #expect(await menuReading(offer, within: .seconds(10)) == nil)
    }

    @Test func aRowsMenuStopsWaitingForMessagesThatDontCome() async throws {
        let clock = ManualClock()
        let offer = try #require(list(EventReader(), clock: clock, messages: Self.neverLoads).offer(for: thread))
        let read = try #require(waiting(offer))
        async let reading = read(.seconds(2))
        await clock.sleepers(1)
        clock.advance(by: .seconds(2))
        #expect(await reading == nil)
    }

    /// The clock never moves, so only the model's own answer can end the wait.
    @Test func aSwipesSheetShowsTheModelsTimes() async {
        let messages = [message("m", minutes: 1)]
        #expect(await list(EventReader()) { _ in messages }.sheetReading(for: thread) == EventReader.reading)
    }

    /// A sheet has no spinner to fill in later, so the model gets only part of its wait before the dates stand in.
    @Test func aSwipesSheetSettlesForTheDatesWhenTheModelIsSlow() async throws {
        let clock = ManualClock()
        let reader = SlowModelReader()
        let messages = [message("m", minutes: 1)]
        let snooze = list(reader, clock: clock) { _ in messages }
        async let reading = snooze.sheetReading(for: thread)
        // Loading is over once the model is asked, so the one wait left is the model's.
        try await reader.asked.opened()
        await clock.sleepers(1)
        #expect(clock.deadlines == [ManualClock.Instant(offset: ListSmartSnooze.sheetModelWait)])
        clock.advance(by: ListSmartSnooze.sheetModelWait)
        #expect(await reading == SlowModelReader.dates)
    }

    /// Mail that isn't on the device yet takes a while to load; the model then gets only what's left of the wait, and
    /// the email's dates still make it.
    @Test func aSlowLoadLeavesTheModelOnlyWhatsLeft() async throws {
        let clock = ManualClock()
        let reader = SlowModelReader()
        let messages = [message("m", minutes: 1)]
        let snooze = list(reader, clock: clock) { _ in
            try await clock.sleep(for: .milliseconds(300))
            return messages
        }
        async let reading = snooze.reading(of: thread, within: .seconds(2))
        // The load's limit and the load itself.
        await clock.sleepers(2)
        clock.advance(by: .milliseconds(300))
        try await reader.asked.opened()
        await clock.sleepers(1)
        #expect(clock.deadlines == [ManualClock.Instant(offset: .seconds(2))])
        clock.advance(by: .seconds(2) - .milliseconds(300))
        #expect(await reading == SlowModelReader.dates)
    }

    @Test func aSwipesSheetDoesntWaitForMessagesThatDontCome() async {
        let clock = ManualClock()
        let snooze = list(EventReader(), clock: clock, messages: Self.neverLoads)
        async let reading = snooze.sheetReading(for: thread)
        await clock.sleepers(1)
        #expect(clock.deadlines == [ManualClock.Instant(offset: ListSmartSnooze.sheetWait)])
        clock.advance(by: ListSmartSnooze.sheetWait)
        #expect(await reading == nil)
    }

    @Test func onlyOneConversationsMenuSuggestsTimes() {
        let model = MailboxViewModel(
            accounts: [], source: .flat(.whole { AsyncThrowingStream { $0.finish() } }), refresh: {},
            smartSnooze: list(EventReader()) { _ in [] })
        let other = ThreadSummary.ID(accountID: thread.accountID, threadID: "u")
        #expect(model.smartSnoozeOffer(for: [thread]) != nil)
        #expect(model.smartSnoozeOffer(for: [thread, other]) == nil)
    }
}
