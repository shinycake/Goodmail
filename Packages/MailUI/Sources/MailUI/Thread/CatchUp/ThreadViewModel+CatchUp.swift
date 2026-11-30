import Foundation
import MailCore

/// Where a conversation's catch-up card stands. The messages' unread marks say what came since the reader last read
/// it, so opening holds back its read mark until the card is decided, from messages that reach the conversation's
/// date: those stored, or, when they stop short of it, what the fetch brings.
enum CatchUpState: Equatable {
    /// The stored messages so far stop short of the conversation's date.
    case waitingForMessages
    /// The fetch finished; the next messages decide, whatever they hold.
    case waitingAfterFetch
    case decided(CatchUp)
}

extension ThreadViewModel {
    /// The card the conversation opens with when several messages came since the reader last read it.
    var catchUp: CatchUp {
        switch catchUpState {
        case .waitingForMessages, .waitingAfterFetch: .hidden
        case .decided(let catchUp): catchUp
        }
    }

    /// Reads the conversation once, after the card is decided: its read mark would take away what the card is about.
    func markOpenedIfOwed() {
        guard owesReadMark, case .decided = catchUpState else { return }
        owesReadMark = false
        actions?.markOpened([thread.id])
    }

    /// Decides the card from `messages` when they reach the conversation's date or the fetch is over, shows it at
    /// once, reading, and hands the new messages to `readCatchUp`. Then reads the conversation.
    func decideCatchUp(
        from messages: [Message], fetched: Bool,
        into reading: AsyncStream<(CatchUp.NewMessages, [Message])>.Continuation
    ) {
        let reachesDate = messages.last.map { $0.date >= thread.date.addingTimeInterval(-1) } ?? false
        switch catchUpState {
        case .decided:
            return
        case .waitingForMessages where !reachesDate && !fetched:
            return
        case .waitingForMessages, .waitingAfterFetch:
            break
        }
        let own = Set(([accountEmail] + accountAliases.map(\.address)).map { $0.lowercased() })
        if let new = CatchUp.newMessages(in: messages, own: own) {
            catchUpState = .decided(.reading(new))
            reading.yield((new, messages))
        } else {
            catchUpState = .decided(.hidden)
        }
        markOpenedIfOwed()
    }

    /// Fetches the latest as opening does (`load()`), then lets the card be decided: at once from what's stored when
    /// the fetch failed, or by the messages it brings.
    func openingLoad(deciding reading: AsyncStream<(CatchUp.NewMessages, [Message])>.Continuation) async {
        let fetched = await load()
        guard let fetched, case .waitingForMessages = catchUpState else { return }
        if fetched {
            catchUpState = .waitingAfterFetch
        } else {
            decideCatchUp(from: received, fetched: true, into: reading)
        }
    }

    /// Reads what the new messages said, off the main actor, and shows it, or who wrote them when no model can say.
    /// Leaving the conversation ends the stream and stops the reading.
    func readCatchUp(_ new: AsyncStream<(CatchUp.NewMessages, [Message])>) async {
        guard let catchUpReader else { return }
        for await (new, messages) in new {
            let points = await Self.points(from: catchUpReader, for: new, in: messages)
            if Task.isCancelled { return }
            // The reader may have closed the card meanwhile.
            guard case .decided(.reading(new)) = catchUpState else { continue }
            catchUpState = .decided(points.map { .summarized(new, points: $0) } ?? .counted(new))
        }
    }

    /// Reading the bodies and asking the model happen off the main actor.
    @concurrent
    nonisolated private static func points(
        from reader: any CatchUpReader, for new: CatchUp.NewMessages, in messages: [Message]
    ) async -> [CatchUp.Point]? {
        await reader.points(for: new, in: messages)
    }

    /// The reader closed the card.
    public func dismissCatchUp() {
        catchUpState = .decided(.hidden)
    }
}
