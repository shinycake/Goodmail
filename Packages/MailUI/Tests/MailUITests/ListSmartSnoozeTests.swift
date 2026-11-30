import Foundation
import MailCore
import Synchronization
import Testing

@testable import MailUI

/// Snoozing from a list's row, by its menu or a swipe, suggests the times its email holds, as the open conversation
/// does, though the list holds only summaries.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ListSmartSnoozeTests {
    /// Reads every email as one event tomorrow, picked by a model, and remembers which emails it read.
    private final class EventReader: SnoozeReader {
        static let reading = SnoozeReading(
            candidates: [SnoozeCandidate(start: .now.addingTimeInterval(2 * 86_400), excerpt: "Festival of Lights")],
            picks: [SnoozePick(candidate: 0, moment: .before, kind: .event)], source: .onDevice)

        private let read = Mutex<[SnoozeContext.Key]>([])
        var keys: [SnoozeContext.Key] { read.withLock { $0 } }

        func read(_ email: SnoozeContext, reach: SnoozeReach) async -> SnoozeReaderResult? {
            read.withLock { $0.append(email.key) }
            return .final(Self.reading)
        }

        func detected(_ email: SnoozeContext) async -> SnoozeReading { .empty }
    }

    /// A model that takes longer than a sheet waits.
    private struct SlowModelReader: SnoozeReader {
        static let dates = SnoozeReading.detected([SnoozeCandidate(start: .now.addingTimeInterval(86_400), excerpt: "")]
        )

        func read(_ email: SnoozeContext, reach: SnoozeReach) async -> SnoozeReaderResult? {
            try? await Task.sleep(for: .seconds(60))
            return nil
        }

        func detected(_ email: SnoozeContext) async -> SnoozeReading { Self.dates }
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

    private func list(
        _ reader: some SnoozeReader, messages: @escaping @Sendable (ThreadSummary.ID) async throws -> [Message]
    ) -> ListSmartSnooze {
        ListSmartSnooze(snooze: SmartSnooze(advisor: SmartSnoozeAdvisor(reader: reader)), messages: messages)
    }

    @Test func aRowsMenuReadsTheConversationsLatestEmail() async throws {
        let reader = EventReader()
        let messages = [message("old", minutes: 1), message("new", minutes: 2)]
        let offer = try #require(list(reader) { _ in messages }.offer(for: thread))
        // A row has no messages on hand, so nothing is ready before the menu's spinner.
        #expect(offer.readyReading() == nil)
        #expect(await offer.reading(within: .seconds(10)) == EventReader.reading)
        #expect(reader.keys.map(\.message.messageID) == ["new"])
    }

    @Test func aRowWhoseMessagesCantBeLoadedSuggestsNothing() async throws {
        let offer = try #require(list(EventReader()) { _ in throw Unreachable() }.offer(for: thread))
        #expect(await offer.reading(within: .seconds(10)) == nil)
    }

    @Test func onlyOneConversationsMenuSuggestsTimes() {
        let model = MailboxViewModel(
            accounts: [], source: .flat(.whole { AsyncThrowingStream { $0.finish() } }), refresh: {},
            smartSnooze: list(EventReader()) { _ in [] })
        let other = ThreadSummary.ID(accountID: thread.accountID, threadID: "u")
        #expect(model.smartSnoozeOffer(for: [thread]) != nil)
        #expect(model.smartSnoozeOffer(for: [thread, other]) == nil)
    }

    @Test func aSwipesSheetShowsTheModelsTimes() async {
        let messages = [message("m", minutes: 1)]
        let snooze = list(EventReader()) { _ in messages }
        #expect(await snooze.sheetReading(for: thread) == EventReader.reading)
    }

    @Test func aSwipesSheetSettlesForTheDatesWhenTheModelIsSlow() async {
        let messages = [message("m", minutes: 1)]
        let snooze = list(SlowModelReader()) { _ in messages }
        #expect(await snooze.sheetReading(for: thread) == SlowModelReader.dates)
    }

    @Test func aSwipesSheetDoesntWaitForMessagesThatDontCome() async {
        let snooze = list(EventReader()) { _ in
            try await Task.sleep(for: .seconds(60))
            return []
        }
        #expect(await snooze.sheetReading(for: thread) == nil)
    }

    @Test func aSheetsSuggestionSaysWhenItIs() {
        let event = Calendar.current.date(byAdding: .day, value: 3, to: .now)!
        let choice = SmartSnoozeChoice(
            date: event.addingTimeInterval(-2 * 3600), relation: .hoursBefore, event: event, kind: .event)
        let when = choice.date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        #expect(choice.sheetTitle == "Before the event, \(when)")
    }
}
