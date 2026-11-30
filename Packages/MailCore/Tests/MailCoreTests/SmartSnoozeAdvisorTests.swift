import Foundation
import MailCore
import Synchronization
import Testing

/// An email is read for smart snooze once, however many ways ask, and only while someone still wants the reading.
@Suite(.timeLimit(.minutes(1)))
struct SmartSnoozeAdvisorTests {
    /// A reader whose readings wait until the test lets them finish.
    private final class GatedReader: SnoozeReader {
        private struct State {
            var started: [SnoozeContext.Key] = []
            var cancelled = 0
            var gates: [CheckedContinuation<Void, Never>] = []
            var isOpen = false
            var provisional: Set<SnoozeContext.Key> = []
            var reaches: [SnoozeReach] = []
        }

        private let state = Mutex(State())

        var started: [SnoozeContext.Key] { state.withLock { $0.started } }
        var cancelled: Int { state.withLock { $0.cancelled } }
        var reaches: [SnoozeReach] { state.withLock { $0.reaches } }

        /// Gives the email's readings as provisional, as when the model is still loading.
        func readProvisionally(_ email: SnoozeContext) {
            state.withLock { _ = $0.provisional.insert(email.key) }
        }

        func read(_ email: SnoozeContext, reach: SnoozeReach) async -> SnoozeReaderResult? {
            state.withLock { state in
                state.started.append(email.key)
                state.reaches.append(reach)
            }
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
            let isProvisional = state.withLock { $0.provisional.contains(email.key) }
            return isProvisional ? .provisional(reading(for: email)) : .final(reading(for: email))
        }

        func detected(_ email: SnoozeContext) async -> SnoozeReading {
            reading(for: email)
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
        async let first = advisor.reading(for: flight, reach: .onDevice)
        async let second = advisor.reading(for: flight, reach: .onDevice)
        await reader.waitForStarts(1)
        reader.open()
        let (a, b) = await (first, second)
        #expect(a == reader.reading(for: flight))
        #expect(b == a)
        #expect(reader.started == [flight.key])
    }

    @Test func theDatesAloneNeitherStartAModelNorAreKept() async {
        let reader = GatedReader()
        let advisor = SmartSnoozeAdvisor(reader: reader)
        let flight = email("flight")
        #expect(await advisor.detectedReading(for: flight) == reader.reading(for: flight))
        #expect(reader.started.isEmpty)
        #expect(advisor.keptReading(for: flight.key) == nil)
    }

    @Test func aKeptReadingIsGivenAtOnce() async {
        let reader = GatedReader()
        let advisor = SmartSnoozeAdvisor(reader: reader)
        let flight = email("flight")
        async let first = advisor.reading(for: flight, reach: .onDevice)
        await reader.waitForStarts(1)
        reader.open()
        _ = await first
        #expect(await advisor.reading(for: flight, reach: .onDevice) == reader.reading(for: flight))
        #expect(reader.started.count == 1)
    }

    @Test func aNewerMessageIsReadAgain() async {
        let reader = GatedReader()
        let advisor = SmartSnoozeAdvisor(reader: reader)
        async let first = advisor.reading(for: email("flight", message: "m1"), reach: .onDevice)
        await reader.waitForStarts(1)
        reader.open()
        _ = await first
        _ = await advisor.reading(for: email("flight", message: "m2"), reach: .onDevice)
        #expect(reader.started.map(\.message.messageID) == ["m1", "m2"])
    }

    @Test func theReadingStopsWhenTheLastCallerStopsWaiting() async {
        let reader = GatedReader()
        let advisor = SmartSnoozeAdvisor(reader: reader)
        let flight = email("flight")
        let waiting = Task { await advisor.reading(for: flight, reach: .onDevice) }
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
        let leaving = Task { await advisor.reading(for: flight, reach: .onDevice) }
        let staying = Task { await advisor.reading(for: flight, reach: .onDevice) }
        // Both join before one leaves, or the first to join could leave alone and stop the reading.
        while advisor.waiting(for: flight.key, reach: .onDevice) < 2 { await Task.yield() }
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
            return await advisor.reading(for: email("flight"), reach: .onDevice)
        }
        cancelled.cancel()
        #expect(await cancelled.value == nil)
        #expect(reader.started.isEmpty)
    }

    @Test func theOldestReadingsAreForgotten() async {
        let reader = GatedReader()
        let advisor = SmartSnoozeAdvisor(reader: reader)
        reader.open()
        for index in 0...SmartSnoozeAdvisor.kept {
            _ = await advisor.reading(for: email("thread \(index)"), reach: .onDevice)
        }
        #expect(advisor.keptReading(for: email("thread 0").key) == nil)
        #expect(advisor.keptReading(for: email("thread 1").key) != nil)
    }

    @Test func aProvisionalReadingIsGivenButReadAgainNextTime() async {
        let reader = GatedReader()
        let advisor = SmartSnoozeAdvisor(reader: reader)
        let flight = email("flight")
        reader.readProvisionally(flight)
        reader.open()
        #expect(await advisor.reading(for: flight, reach: .onDevice) == reader.reading(for: flight))
        #expect(advisor.keptReading(for: flight.key) == nil)
        _ = await advisor.reading(for: flight, reach: .onDevice)
        #expect(reader.started.count == 2)
    }

    @Test func aWiderReachIsAReadingOfItsOwn() async {
        let reader = GatedReader()
        let advisor = SmartSnoozeAdvisor(reader: reader)
        let flight = email("flight")
        reader.readProvisionally(flight)
        reader.open()
        _ = await advisor.reading(for: flight, reach: .onDevice)
        _ = await advisor.reading(for: flight, reach: .anyModel)
        #expect(reader.reaches == [.onDevice, .anyModel])
    }
}
