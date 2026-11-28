import MailCore
import Synchronization
import Testing

/// What a process makes once and shares is kept only when making it worked.
@Suite(.timeLimit(.minutes(1)))
struct MadeOnceTests {
    private struct Shut: Error {}

    /// Counts the tries at making.
    private final class Tries: Sendable {
        private let made = Mutex(0)
        var count: Int { made.withLock { $0 } }

        /// The number of this try, from one.
        func next() -> Int {
            made.withLock {
                $0 += 1
                return $0
            }
        }
    }

    @Test func whatWasMadeIsKept() async throws {
        let tries = Tries()
        let once = MadeOnce { tries.next() }
        #expect(try await once.value() == 1)
        #expect(try await once.value() == 1)
        #expect(tries.count == 1)
    }

    @Test func aTryThatFailedIsNotKept() async throws {
        let tries = Tries()
        let once = MadeOnce<Int> {
            let attempt = tries.next()
            guard attempt > 2 else { throw Shut() }
            return attempt
        }
        await #expect(throws: Shut.self) { try await once.value() }
        await #expect(throws: Shut.self) { try await once.value() }
        #expect(try await once.value() == 3, "the next to ask tries again")
        #expect(try await once.value() == 3, "and what worked is kept")
        #expect(tries.count == 3)
    }

    /// However the askers fall around a try under way, they get the one value it made.
    @Test func everyoneWhoAsksSharesOneTry() async throws {
        let tries = Tries()
        let (started, start) = AsyncStream.makeStream(of: Void.self)
        let (opened, open) = AsyncStream.makeStream(of: Void.self)
        let once = MadeOnce<Int> {
            let attempt = tries.next()
            start.yield()
            for await _ in opened { break }
            return attempt
        }

        let values = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<8 { group.addTask { try await once.value() } }
            for await _ in started { break }
            open.yield()
            return try await group.reduce(into: [Int]()) { $0.append($1) }
        }

        #expect(values == Array(repeating: 1, count: 8))
        #expect(tries.count == 1)
    }

    /// Whoever waited on a try that failed learns why. The rest share the one try after it, which is kept.
    @Test func thoseWhoWaitedOnATryThatFailedAllFail() async throws {
        let tries = Tries()
        let (started, start) = AsyncStream.makeStream(of: Void.self)
        let (opened, open) = AsyncStream.makeStream(of: Void.self)
        let once = MadeOnce<Int> {
            let attempt = tries.next()
            guard attempt > 1 else {
                start.yield()
                for await _ in opened { break }
                throw Shut()
            }
            return attempt
        }

        let results = await withTaskGroup(of: Result<Int, any Error>.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    do { return .success(try await once.value()) } catch { return .failure(error) }
                }
            }
            for await _ in started { break }
            // Lets the others reach the try under way. However many did, the rest of the test holds.
            for _ in 0..<50 { await Task.yield() }
            open.yield()
            return await group.reduce(into: [Result<Int, any Error>]()) { $0.append($1) }
        }

        let made = results.compactMap { try? $0.get() }
        let failures = results.count - made.count
        #expect(failures >= 1, "whoever started the try")
        #expect(
            results.allSatisfy { result in
                switch result {
                case .success(let value): value == 2
                case .failure(let error): error is Shut
                }
            })
        #expect(tries.count == (made.isEmpty ? 1 : 2), "never a try of one's own for each who asked")
    }
}
