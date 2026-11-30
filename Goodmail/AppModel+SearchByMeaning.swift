import Foundation
import MailCore
import MailSense

extension AppModel {
    /// Search by meaning on Apple's model or, in a debug build launched with `-GoodmailCannedRelatedWords YES`, on
    /// canned words, since the Simulator may have no model: for UI tests and screenshots.
    static func makeQueryWidener(engine: SenseEngine) -> any QueryWidener {
        #if DEBUG
            if UserDefaults.standard.bool(forKey: "GoodmailCannedRelatedWords") { return CannedQueryWidener() }
        #endif
        return ModelQueryWidener(engine: engine)
    }
}

#if DEBUG
    /// The words a model gives for a search about a refund, whatever was typed.
    nonisolated private struct CannedQueryWidener: QueryWidener {
        func words(for query: String) async -> [String] {
            ["return", "approved", "money back", "החזר"]
        }
    }
#endif
