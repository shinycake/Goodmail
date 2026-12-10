import Foundation
import Synchronization
import Testing

@testable import MailCore

/// The background pass that reads the Inbox for its suggestions, by rules and then by Apple's model.
@Suite(.timeLimit(.minutes(1)))
struct TriageMakerTests {
    /// Conversations in memory, read by a model that answers as told.
    final class World: Sendable {
        let waiting = Mutex<[Triage.Candidate]>([])
        let ruled = Mutex<[Triage.Ruled]>([])
        let read = Mutex<[Triage.Read]>([])
        let answers = Mutex<[String: Triage.Outcome]>([:])
        let modelCalls = Mutex(0)

        func add(_ threadID: String, body: String = "This week's news") {
            let message = Message(
                id: Message.ID(accountID: AccountID(rawValue: "a"), messageID: threadID), threadID: threadID,
                from: Contact(name: nil, address: "news@shop.example"), subject: "News", date: .now,
                body: MessageBody(plain: body))
            waiting.withLock {
                $0.append(
                    Triage.Candidate(
                        thread: ThreadSummary.ID(accountID: AccountID(rawValue: "a"), threadID: threadID), date: .now,
                        latest: message, readerWrote: false))
            }
        }

        func maker(use: @escaping @Sendable () -> TriageMaker.Use = { .withModel }) -> TriageMaker {
            TriageMaker(
                reader: Reader(world: self), use: use, timeZone: { .gmt },
                store: TriageMaker.Store(
                    candidates: { limit in self.waiting.withLock { Array($0.prefix(limit)) } },
                    recordRuled: { ruled in
                        self.ruled.withLock { $0 += ruled }
                        let done = Set(ruled.map(\.thread))
                        self.waiting.withLock { $0.removeAll { done.contains($0.thread) } }
                    },
                    pending: { limit in
                        let done = Set(self.read.withLock { $0.filter { $0.outcome != .later }.map(\.thread) })
                        return self.ruled.withLock { ruled in
                            ruled.filter { $0.facts.wantsReading && !done.contains($0.thread) }.prefix(limit).map {
                                Triage.Pending(
                                    thread: $0.thread, date: $0.date,
                                    latest: Message(
                                        id: Message.ID(accountID: $0.thread.accountID, messageID: $0.thread.threadID),
                                        threadID: $0.thread.threadID, from: Contact(name: nil, address: "n@x.com"),
                                        subject: "News", date: $0.date, body: MessageBody(plain: "")))
                            }
                        }
                    },
                    recordRead: { read in self.read.withLock { $0 += read.filter { $0.outcome != .later } } }))
        }
    }

    struct Reader: TriageReader {
        let world: World
        func triage(of message: Message) async -> Triage.Outcome {
            world.modelCalls.withLock { $0 += 1 }
            return world.answers.withLock { $0[message.threadID] } ?? .answered(.newsletter, .informational)
        }
    }

    @Test func rulesReadEverythingFirstThenTheModelReadsWhatTheyLeaveOpen() async {
        let world = World()
        for index in 0..<(TriageMaker.ruleBatch + 2) { world.add("t\(index)") }
        world.add("code", body: "Your verification code is 482913.")
        let maker = world.maker()
        await maker.start()
        await maker.settled()
        #expect(world.waiting.withLock { $0.isEmpty })
        #expect(world.ruled.withLock { $0.count } == TriageMaker.ruleBatch + 3)
        #expect(world.read.withLock { $0.count } == TriageMaker.ruleBatch + 2, "the code isn't read by the model")
    }

    @Test func withoutTheModelOnlyTheRulesRead() async {
        let world = World()
        world.add("t")
        let maker = world.maker(use: { .rulesOnly })
        await maker.start()
        await maker.settled()
        #expect(world.ruled.withLock { $0.count } == 1)
        #expect(world.modelCalls.withLock { $0 } == 0)
    }

    @Test func offNothingIsRead() async {
        let world = World()
        world.add("t")
        let maker = world.maker(use: { .off })
        await maker.start()
        await maker.settled()
        #expect(world.ruled.withLock { $0.isEmpty })
    }

    @Test func whenTheModelCantAnswerNowTheRunEndsAndKeepsWhatItRead() async {
        let world = World()
        for name in ["first", "busy", "after"] { world.add(name) }
        world.answers.withLock { $0["busy"] = .later }
        let maker = world.maker()
        await maker.start()
        await maker.settled()
        #expect(world.read.withLock { $0.map(\.thread.threadID) } == ["first"])
        #expect(world.ruled.withLock { $0.count } == 3, "the rules' reading isn't held up")
    }
}
