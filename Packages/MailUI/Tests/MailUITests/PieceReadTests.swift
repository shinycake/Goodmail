import Foundation
import Testing
import UniformTypeIdentifiers

@testable import MailUI

/// A provider told to stop copying may never call back, so a read that is cancelled ends by itself: whoever awaits
/// what it found goes on, with nothing, instead of waiting for ever with the provider in hand.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PieceReadTests {
    @Test func cancellingEndsTheReadForWhoeverAwaitsIt() async {
        let read = SharedItems.PieceRead()
        let progress = Progress(totalUnitCount: 1)
        read.started(progress)
        let (begun, beginning) = AsyncStream.makeStream(of: Void.self)
        let found = Task {
            beginning.yield()
            return await read.piece()
        }
        // The task runs on this actor and gives it up only once it waits for the piece, so by now it does.
        for await _ in begun { break }

        read.cancel()

        #expect(await found.value == nil)
        #expect(progress.isCancelled, "and the provider is told to stop copying")
    }

    @Test func whatTheProviderDeliversAfterTheReadWasCancelledIsDropped() async {
        let read = SharedItems.PieceRead()
        read.cancel()
        read.deliver(.text("late"))
        #expect(await read.piece() == nil)
    }

    @Test func aReadCancelledBeforeItsProgressCameStopsItAsItComes() {
        let read = SharedItems.PieceRead()
        read.cancel()
        let progress = Progress(totalUnitCount: 1)
        read.started(progress)
        #expect(progress.isCancelled)
    }

    @Test func cancellingAReadThatIsDoneKeepsWhatItFound() async {
        let read = SharedItems.PieceRead()
        let progress = Progress(totalUnitCount: 1)
        read.started(progress)
        read.deliver(.text("in time"))
        read.cancel()

        guard case .text("in time") = await read.piece() else {
            Issue.record("the piece delivered before the cancel is still the read's")
            return
        }
        #expect(!progress.isCancelled)
    }

    /// As a picker that finishes while a long video is still coming out of the library: the task that waits for the
    /// file is cancelled, and ends.
    @Test func theTaskWaitingForAFileStillBeingCopiedEndsWhenItIsCancelled() async {
        let (copying, started) = AsyncStream.makeStream(of: Void.self)
        let provider = NSItemProvider()
        // A copy that never ends by itself and never calls back, as a provider told to stop needn't.
        provider.registerFileRepresentation(for: .movie) { _ in
            started.yield()
            return Progress(totalUnitCount: 100)
        }
        let waiting = Task { await SharedItems.file(of: provider, as: .movie, room: .max) }
        for await _ in copying { break }

        waiting.cancel()

        #expect(await waiting.value == nil)
    }

    /// How many ways of reading an item were tried.
    @MainActor
    private final class Tried {
        var count = 0
    }

    /// An item can be read several ways, each tried when the one before it found nothing. A read that found nothing
    /// because its task was cancelled isn't followed by the next: that would ask the app the item came from to
    /// prepare it again, only to be told to stop.
    @Test func aCancelledTaskTriesNoOtherWayToReadAnItem() async {
        let tried = Tried()
        let (begun, beginning) = AsyncStream.makeStream(of: Void.self)
        let never = AsyncStream.makeStream(of: Void.self)
        let reading = Task {
            await SharedItems.piece(trying: [SharedItems.Reading.link, .text]) { _ in
                tried.count += 1
                beginning.yield()
                // Finds nothing, once its task is cancelled: as a read told to stop.
                for await _ in never.stream {}
                return nil
            }
        }
        for await _ in begun { break }

        reading.cancel()

        #expect(await reading.value == nil)
        #expect(tried.count == 1)
        never.continuation.finish()
    }
}
