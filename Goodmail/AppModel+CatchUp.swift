import Foundation
import MailCore
import MailSense

extension AppModel {
    /// Catch-up on Apple's models or, in a debug build launched with `-GoodmailCannedCatchUp YES`, on canned points,
    /// since the Simulator may have no model: for UI tests and screenshots.
    static func makeCatchUpReader(engine: SenseEngine) -> any CatchUpReader {
        #if DEBUG
            if UserDefaults.standard.bool(forKey: "GoodmailCannedCatchUp") { return CannedCatchUpReader() }
        #endif
        return ModelCatchUpReader(engine: engine)
    }
}

#if DEBUG
    /// The same points for every conversation, as a model says them, from its first two senders.
    nonisolated private struct CannedCatchUpReader: CatchUpReader {
        func points(for new: CatchUp.NewMessages, in messages: [Message]) async -> [CatchUp.Point]? {
            let first = new.senders.first ?? ""
            let second = new.senders.dropFirst().first ?? first
            return [
                CatchUp.Point(who: first, said: "Moved the design review to Tuesday at 10."),
                CatchUp.Point(who: second, said: "Sent the updated slides and asked for comments by Monday."),
            ]
        }
    }
#endif
