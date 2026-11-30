import Foundation
import Synchronization
import Testing

@testable import MailCore

/// The background pass that gives conversations their gists.
@Suite(.timeLimit(.minutes(1)))
struct GistMakerTests {
    /// Conversations in memory, read for gists by a reader that answers as told.
    final class World: Sendable {
        let waiting = Mutex<[Gist.Candidate]>([])
        let kept = Mutex<[Gist.Read]>([])
        let answers = Mutex<[String: Gist.Outcome]>([:])
        let readCount = Mutex(0)

        func add(_ threadID: String, messages: Int = 1, words: Int = 700, bulk: Bool = true) {
            let message = Message(
                id: Message.ID(accountID: AccountID(rawValue: "a"), messageID: threadID), threadID: threadID,
                from: Contact(name: nil, address: "news@shop.example"), subject: "Deals", date: .now,
                body: MessageBody(plain: Array(repeating: "word", count: words).joined(separator: " ")),
                unsubscribe: bulk ? .page(URL(string: "https://shop.example/leave")!) : nil)
            waiting.withLock {
                $0.append(
                    Gist.Candidate(
                        thread: ThreadSummary.ID(accountID: AccountID(rawValue: "a"), threadID: threadID), date: .now,
                        messageCount: messages, latest: message))
            }
        }

        func maker(isOn: @escaping @Sendable () -> Bool = { true }) -> GistMaker {
            GistMaker(
                reader: Reader(world: self), isOn: isOn,
                candidates: { _, limit in self.waiting.withLock { Array($0.prefix(limit)) } },
                record: { read in
                    self.kept.withLock { $0 += read.filter { $0.outcome != .later } }
                    let done = Set(read.filter { $0.outcome != .later }.map(\.thread))
                    self.waiting.withLock { $0.removeAll { done.contains($0.thread) } }
                })
        }
    }

    struct Reader: GistReader {
        let world: World
        func gist(of message: Message) async -> Gist.Outcome {
            world.readCount.withLock { $0 += 1 }
            return world.answers.withLock { $0[message.id.messageID] } ?? .line("About \(message.threadID)")
        }
    }

    @Test func everyWaitingConversationIsReadInBatchesAndWhatIsntWantedIsntAskedAbout() async {
        let world = World()
        for index in 0..<(GistMaker.batch + 3) { world.add("t\(index)") }
        world.add("short", words: 10)
        let maker = world.maker()
        await maker.start()
        await maker.settled()
        #expect(world.waiting.withLock { $0.isEmpty })
        #expect(world.kept.withLock { $0.count } == GistMaker.batch + 4)
        #expect(world.kept.withLock { $0.first { $0.thread.threadID == "short" }?.outcome } == Gist.Outcome.none)
        #expect(world.readCount.withLock { $0 } == GistMaker.batch + 3, "the short one isn't read by the model")
    }

    @Test func whenTheModelCantAnswerNowTheRunEndsAndKeepsWhatItRead() async {
        let world = World()
        world.add("first")
        world.add("busy")
        world.add("after")
        world.answers.withLock { $0["busy"] = .later }
        let maker = world.maker()
        await maker.start()
        await maker.settled()
        #expect(world.kept.withLock { $0.map(\.thread.threadID) } == ["first"])
        #expect(world.waiting.withLock { $0.map(\.thread.threadID) } == ["busy", "after"])
    }

    @Test func turnedOffItReadsNothing() async {
        let world = World()
        world.add("t")
        let maker = world.maker(isOn: { false })
        await maker.start()
        await maker.settled()
        #expect(world.readCount.withLock { $0 } == 0)
    }

    @Test func suspendedItStartsNothingUntilItResumes() async {
        let world = World()
        world.add("t")
        let maker = world.maker()
        await maker.suspend()
        await maker.start()
        await maker.settled()
        #expect(world.readCount.withLock { $0 } == 0)
        await maker.resume()
        await maker.start()
        await maker.settled()
        #expect(world.kept.withLock { $0.map(\.thread.threadID) } == ["t"])
    }

    @Test func aMessageTheModelCantReadDoesntHoldUpTheRest() async {
        let world = World()
        world.add("broken")
        world.add("fine")
        world.answers.withLock { $0["broken"] = Gist.Outcome(SenseFailure.timedOut) }
        let maker = world.maker()
        await maker.start()
        await maker.settled()
        #expect(world.kept.withLock { $0.map(\.thread.threadID) } == ["broken", "fine"])
        #expect(world.waiting.withLock { $0.isEmpty })
    }
}
