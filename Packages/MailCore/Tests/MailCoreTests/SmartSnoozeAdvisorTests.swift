import Foundation
import MailCore
import Synchronization
import Testing

/// An email is read for smart snooze once, however many ways ask, and only while someone still wants the reading.
struct SmartSnoozeAdvisorTests {
    /// A reader whose readings wait until the test lets them finish.
    private final class GatedReader: SnoozeReader {
        private struct State {
            var started: [SnoozeContext.Key] = []
            var cancelled = 0
            var gates: [CheckedContinuation<Void, Never>] = []
            var isOpen = false
        }

        private let state = Mutex(State())

        var started: [SnoozeContext.Key] { state.withLock { $0.started } }
        var cancelled: Int { state.withLock { $0.cancelled } }

        func read(_ email: SnoozeContext) async -> SnoozeReading? {
            state.withLock { $0.started.append(email.key) }
            await withCheckedContinuation { continuation in
                let wait = state.withLock { state in
                    if !state.isOpen { state.gates.append(continuation) }
                    return !state.isOpen
                }
                if !wait { continuation.resume() }
            }
            guard !Task.isCancelled else {
                state.withLock { $0.cancelled += 1 }
                return nil
            }
            return reading(for: email)
        }

        func reading(for email: SnoozeContext) -> SnoozeReading {
            .detected([SnoozeCandidate(start: email.sent, excerpt: email.subject)])
        }

        /// Lets every reading go on, now and from now on.
        func open() {
            let gates = state.withLock { state in
                state.isOpen = true
                defer { state.gates = [] }
                return state.gates
            }
            for gate in gates { gate.resume() }
        }

        /// Waits until `count` readings have started.
        func waitForStarts(_ count: Int) async {
            while started.count < count { await Task.yield() }
        }
    }

    private let account = AccountID(rawValue: "account")

    private func email(_ thread: String, message: String = "m1") -> SnoozeContext {
        SnoozeContext(
            key: SnoozeContext.Key(
                thread: ThreadSummary.ID(accountID: account, threadID: thread),
                message: Message.ID(accountID: account, messageID: message)),
            subject: thread, sender: "Dana", text: "", sent: Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func callersAskingTogetherShareOneReading() async {
        let reader = GatedReader()
        let advisor = SmartSnoozeAdvisor(reader: reader)
        let flight = email("flight")
        async let first = advisor.reading(for: flight)
        async let second = advisor.reading(for: flight)
        await reader.waitForStarts(1)
        reader.open()
        let (a, b) = await (first, second)
        #expect(a == reader.reading(for: flight))
        #expect(b == a)
        #expect(reader.started == [flight.key])
    }

    @Test func aKeptReadingIsGivenAtOnce() async {
        let reader = GatedReader()
        let advisor = SmartSnoozeAdvisor(reader: reader)
        let flight = email("flight")
        async let first = advisor.reading(for: flight)
        await reader.waitForStarts(1)
        reader.open()
        _ = await first
        #expect(await advisor.reading(for: flight) == reader.reading(for: flight))
        #expect(reader.started.count == 1)
    }

    @Test func aNewerMessageIsReadAgain() async {
        let reader = GatedReader()
        let advisor = SmartSnoozeAdvisor(reader: reader)
        async let first = advisor.reading(for: email("flight", message: "m1"))
        await reader.waitForStarts(1)
        reader.open()
        _ = await first
        _ = await advisor.reading(for: email("flight", message: "m2"))
        #expect(reader.started.map(\.message.messageID) == ["m1", "m2"])
    }

    @Test func theReadingStopsWhenTheLastCallerStopsWaiting() async {
        let reader = GatedReader()
        let advisor = SmartSnoozeAdvisor(reader: reader)
        let flight = email("flight")
        let waiting = Task { await advisor.reading(for: flight) }
        await reader.waitForStarts(1)
        waiting.cancel()
        #expect(await waiting.value == nil)
        reader.open()
        while reader.cancelled == 0 { await Task.yield() }
        #expect(advisor.keptReading(for: flight.key) == nil)
    }

    @Test func oneCallerStoppingLeavesTheReadingForTheOthers() async {
        let reader = GatedReader()
        let advisor = SmartSnoozeAdvisor(reader: reader)
        let flight = email("flight")
        let leaving = Task { await advisor.reading(for: flight) }
        let staying = Task { await advisor.reading(for: flight) }
        await reader.waitForStarts(1)
        leaving.cancel()
        #expect(await leaving.value == nil)
        reader.open()
        #expect(await staying.value == reader.reading(for: flight))
        #expect(reader.cancelled == 0)
    }

    @Test func aCancelledCallerGetsNothingAndStartsNothing() async {
        let reader = GatedReader()
        let advisor = SmartSnoozeAdvisor(reader: reader)
        let cancelled = Task {
            while !Task.isCancelled { await Task.yield() }
            return await advisor.reading(for: email("flight"))
        }
        cancelled.cancel()
        #expect(await cancelled.value == nil)
        #expect(reader.started.isEmpty)
    }

    @Test func theOldestReadingsAreForgotten() async {
        let reader = GatedReader()
        let advisor = SmartSnoozeAdvisor(reader: reader)
        reader.open()
        for index in 0...SmartSnoozeAdvisor.kept { _ = await advisor.reading(for: email("thread \(index)")) }
        #expect(advisor.keptReading(for: email("thread 0").key) == nil)
        #expect(advisor.keptReading(for: email("thread 1").key) != nil)
    }
}
