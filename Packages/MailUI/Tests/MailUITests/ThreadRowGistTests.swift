import Foundation
import MailCore
import Testing

@testable import MailUI

/// A row previews its gist when it has one, and VoiceOver says who wrote it.
@MainActor
struct ThreadRowGistTests {
    func thread(gist: String?) -> ThreadSummary {
        ThreadSummary(
            id: ThreadSummary.ID(accountID: AccountID(rawValue: "a"), threadID: "t"), subject: "Deals",
            snippet: "View in browser", sender: Contact(name: nil, address: "news@shop.example"), date: .now,
            isUnread: true, messageCount: 1, labelIDs: [], gist: gist)
    }

    @Test func theGistTakesTheSnippetsPlaceAndSaysSo() {
        let summarized = thread(gist: "Sale ends Friday")
        #expect(summarized.preview == "Sale ends Friday")
        #expect(summarized.spokenPreview == "Summarized by Apple Intelligence: Sale ends Friday")
        #expect(thread(gist: nil).preview == "View in browser")
        #expect(thread(gist: nil).spokenPreview == "View in browser")
    }
}
