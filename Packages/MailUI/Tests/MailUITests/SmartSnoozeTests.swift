import Foundation
import MailCore
import MailCoreTesting
import Synchronization
import Testing

@testable import MailUI

/// Opening a conversation reads its latest email for smart snooze ahead of the menu, and the menu titles its times.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SmartSnoozeTests {
    /// Records what it was asked to read, and reads every email the same way.
    private final class RecordingReader: SnoozeReader {
        private let asked = Mutex<[(key: SnoozeContext.Key, reach: SnoozeReach)]>([])
        var keys: [SnoozeContext.Key] { asked.withLock { $0.map(\.key) } }
        var reaches: [SnoozeReach] { asked.withLock { $0.map(\.reach) } }

        func read(_ email: SnoozeContext, reach: SnoozeReach) async -> SnoozeReaderResult? {
            asked.withLock { $0.append((email.key, reach)) }
            return .final(.empty)
        }

        func detected(_ email: SnoozeContext) async -> SnoozeReading { .empty }
    }

    /// A model that takes longer than anyone waits, as one busy with list previews after a sync does: it answers
    /// only by stopping when it is cancelled. `asked` opens once it starts reading.
    struct SlowModelReader: SnoozeReader {
        static let dates = SnoozeReading.detected([SnoozeCandidate(start: .now.addingTimeInterval(86_400), excerpt: "")]
        )

        let asked = Gate()

        func read(_ email: SnoozeContext, reach: SnoozeReach) async -> SnoozeReaderResult? {
            asked.open()
            try? await Gate().opened()
            return nil
        }

        func detected(_ email: SnoozeContext) async -> SnoozeReading { Self.dates }
    }

    /// A model that answers at once.
    private struct QuickModelReader: SnoozeReader {
        static let reading = SnoozeReading(
            candidates: [SnoozeCandidate(start: .now.addingTimeInterval(86_400), excerpt: "")],
            picks: [SnoozePick(candidate: 0, moment: .at)], source: .onDevice)

        func read(_ email: SnoozeContext, reach: SnoozeReach) async -> SnoozeReaderResult? { .final(Self.reading) }
        func detected(_ email: SnoozeContext) async -> SnoozeReading { .empty }
    }

    private let account = AccountID(rawValue: "a1")

    private func message(_ id: String, minutes: Double) -> Message {
        Message(
            id: Message.ID(accountID: account, messageID: id), threadID: "t",
            from: Contact(name: "Dana", address: "dana@example.com"), subject: "Trip",
            date: Date(timeIntervalSince1970: 1_800_000_000 + minutes * 60), body: MessageBody(plain: "Thursday 3 PM"))
    }

    /// A conversation whose messages come once and then stay, as an open conversation's do.
    private func model(in mailbox: Mailbox, reader: RecordingReader, messages: [Message]) -> ThreadViewModel {
        ThreadViewModel(
            thread: ThreadSummary(
                id: .init(accountID: account, threadID: "t"), subject: "Trip", snippet: "",
                sender: messages[0].from, date: .now, isUnread: false, messageCount: messages.count, labelIDs: []),
            mailbox: mailbox, accountEmail: "me@example.com", accountColor: .blue,
            messages: {
                AsyncThrowingStream { $0.yield(messages) }
            },
            load: {}, attachmentData: { _, _ in Data() }, source: { _ in Data() },
            smartSnooze: SmartSnooze(advisor: SmartSnoozeAdvisor(reader: reader)))
    }

    @Test func openingAConversationReadsItsLatestEmail() async {
        let reader = RecordingReader()
        let messages = [message("old", minutes: 1), message("new", minutes: 2)]
        let model = model(in: .inbox, reader: reader, messages: messages)
        let observing = Task { await model.observe() }
        while reader.keys.isEmpty { await Task.yield() }
        observing.cancel()
        await observing.value
        #expect(reader.keys.map(\.message.messageID) == ["new"])
        // Reading ahead never reaches Private Cloud Compute.
        #expect(reader.reaches == [.onDevice])
        guard case .shown(_, let email) = model.smartSnoozeOffer?.source else {
            Issue.record("An open conversation reads the messages it shows")
            return
        }
        #expect(email()?.key.message.messageID == "new")
    }

    @Test(arguments: [Mailbox.spam, .trash])
    func aConversationThatCantBeSnoozedIsntRead(mailbox: Mailbox) async {
        let reader = RecordingReader()
        let model = model(in: mailbox, reader: reader, messages: [message("m", minutes: 1)])
        let observing = Task { await model.observe() }
        while model.messages.isEmpty { await Task.yield() }
        observing.cancel()
        await observing.value
        #expect(reader.keys.isEmpty)
        #expect(model.smartSnoozeOffer == nil)
    }

    private var email: SnoozeContext {
        get throws {
            try #require(
                SnoozeContext(thread: .init(accountID: account, threadID: "t"), messages: [message("m", minutes: 1)]))
        }
    }

    @Test func aMenuWhoseModelIsTooSlowShowsTheEmailsDates() async throws {
        let clock = ManualClock()
        let snooze = SmartSnooze(advisor: SmartSnoozeAdvisor(reader: SlowModelReader()), clock: clock)
        let email = try self.email
        async let reading = snooze.menuReading(for: email, within: .seconds(2))
        await clock.sleepers(1)
        #expect(clock.deadlines == [ManualClock.Instant(offset: .seconds(2))])
        clock.advance(by: .seconds(2))
        #expect(await reading == SlowModelReader.dates)
    }

    /// The clock never moves, so only the model's own answer can end the wait.
    @Test func aMenuShowsTheModelsReadingWhenItComesInTime() async throws {
        let snooze = SmartSnooze(advisor: SmartSnoozeAdvisor(reader: QuickModelReader()), clock: ManualClock())
        #expect(await snooze.menuReading(for: try email, within: .seconds(2)) == QuickModelReader.reading)
    }

    @Test func onlyTimesAModelChoseAreMarkedAsAppleIntelligence() {
        #expect(SmartSnoozeMenu.symbol(for: .onDevice) == "apple.intelligence")
        #expect(SmartSnoozeMenu.symbol(for: .privateCloud) == "apple.intelligence")
        #expect(SmartSnoozeMenu.heading(for: .onDevice) == "Suggested by Apple Intelligence")
        #expect(SmartSnoozeMenu.symbol(for: .detectorOnly) == "sparkles")
        #expect(SmartSnoozeMenu.heading(for: .detectorOnly) == "Suggested")
    }

    @Test func titlesNameWhatTheTimeIsFor() {
        let event = Date(timeIntervalSince1970: 1_800_000_000)
        let named = SmartSnoozeChoice(
            date: event, relation: .dayBefore, event: event, kind: .travel, name: "flight to Rome")
        #expect(named.title == "Day before flight to Rome")
        let kindOnly = SmartSnoozeChoice(date: event, relation: .after, event: event, kind: .meeting)
        #expect(kindOnly.title == "After the meeting")
        let dateOnly = SmartSnoozeChoice(date: event, relation: .dayBefore, event: event)
        #expect(
            dateOnly.title == "Day before \(event.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))"
        )
    }
}
