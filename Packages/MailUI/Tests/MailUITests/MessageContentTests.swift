import Foundation
import MailCore
import Testing

@testable import MailUI

/// A message's page is made of its body, the parts its `cid:` URLs can name, and whether remote content loads.
/// Anything else that changes about the message, as its labels do with every star and mark as read, leaves the page.
@MainActor
struct MessageContentTests {
    private let logo = MailCore.Attachment(
        id: "1.2", filename: "logo.png", mimeType: "image/png", size: 2_048, contentID: "logo@example.com",
        isInline: true)
    private let report = MailCore.Attachment(id: "2", filename: "Report.pdf", mimeType: "application/pdf", size: 90_000)

    private func message(
        _ id: String = "m", labels: Set<String> = ["INBOX", "UNREAD"],
        html: String = #"<p>See the plan</p><img src="cid:logo@example.com">"#,
        attachments: [MailCore.Attachment]? = nil
    ) -> Message {
        Message(
            id: Message.ID(accountID: AccountID(rawValue: "a"), messageID: id), threadID: "t",
            from: Contact(name: "Dana", address: "dana@example.com"), subject: "Plan",
            date: Date(timeIntervalSince1970: 1_800_000_000), labelIDs: labels, body: MessageBody(html: html),
            attachments: attachments ?? [logo, report])
    }

    private func content(_ message: Message, allowsRemoteContent: Bool = false) -> MessageWebView.Content {
        MessageWebView.Content(message: message, allowsRemoteContent: allowsRemoteContent)
    }

    @Test(arguments: [["INBOX"], ["INBOX", "STARRED"], ["TRASH"], []] as [Set<String>])
    func aMessageWhoseLabelsChangedIsTheSamePage(labels: Set<String>) {
        #expect(content(message(labels: labels)) == content(message()))
    }

    @Test func whatThePageDoesNotShowLeavesItToo() {
        var changed = message()
        changed.snippet = "See the plan"
        changed.subject = "Re: Plan"
        changed.attachments = [logo]
        #expect(content(changed) == content(message()), "a file that isn't inline is the card's, not the page's")
    }

    @Test func anotherBodyIsAnotherPage() {
        #expect(content(message(html: "<p>See the new plan</p>")) != content(message()))
    }

    @Test func anInlinePartThatChangedIsAnotherPage() {
        var other = logo
        other.contentID = "banner@example.com"
        #expect(content(message(attachments: [other, report])) != content(message()))
        #expect(content(message(attachments: [report])) != content(message()), "the part is gone")
    }

    /// Gmail names a part's bytes anew with every fetch of its message, and a conversation is fetched again each time
    /// it is opened: the page that shows must not reload for that, folding its quotes again under the reader.
    @Test func aPartFetchedAgainUnderANewTokenIsTheSamePage() {
        var first = logo
        first.fetchToken = "token of the first fetch"
        var second = logo
        second.fetchToken = "token of the second fetch"
        #expect(content(message(attachments: [second, report])) == content(message(attachments: [first, report])))
        #expect(
            content(message(attachments: [second, report])).inline.parts.first?.fetchToken
                == "token of the second fetch", "which whoever fetches the part still gets")
    }

    @Test func loadingRemoteContentIsAnotherPageOfTheSameMessage() {
        let blocked = content(message())
        let loaded = content(message(), allowsRemoteContent: true)
        #expect(blocked != loaded)
        #expect(blocked.inline.message == loaded.inline.message)
    }

    @Test func theSameBodyInAnotherMessageIsAnotherPage() {
        #expect(content(message("n")) != content(message("m")))
    }

    // MARK: - `cid:` URLs

    @Test func aCIDURLNamesThePartWithItsContentID() throws {
        let parts = InlineParts(of: message())
        #expect(parts.parts == [logo], "only a part with a Content-ID can be named")
        #expect(parts.part(for: URL(string: "cid:logo@example.com")) == logo)
        #expect(parts.part(for: URL(string: "cid:logo%40example.com")) == logo, "percent-encoded in the body")
        #expect(parts.part(for: URL(string: "cid:LOGO@Example.com")) == logo, "whatever its letters' case")
    }

    @Test(arguments: ["cid:other@example.com", "cid:", "https://example.com/logo@example.com"])
    func aURLThatNamesNoPartOfTheMessageFindsNone(url: String) {
        #expect(InlineParts(of: message()).part(for: URL(string: url)) == nil)
    }

    @Test func noURLFindsNoPart() {
        #expect(InlineParts(of: message()).part(for: nil) == nil)
    }
}
