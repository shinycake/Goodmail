import Foundation
import Testing

@testable import MailCore

/// A list that sends no `List-Unsubscribe` header is still left through the "Unsubscribe" link in its footer, when
/// that link goes to the sender's own site.
@Suite(.timeLimit(.minutes(1)))
struct UnsubscribeFooterTests {
    @Test func aFooterLinkToTheSendersSiteIsAPage() {
        // As LeetCode sends it through Amazon SES: no list headers, the link's query escaped for HTML.
        let html = """
            <p>Get Premium for $129</p>
            <p>© 2026 LeetCode, LLC. All rights reserved. · <a href="https://leetcode.com/T7/?e=a%40b.com&amp;k=unsubscribe" \
            style="color:#999">Unsubscribe</a></p>
            """
        #expect(
            Unsubscribe(footerOf: html, sender: "no-reply@leetcode.com")
                == .page(URL(string: "https://leetcode.com/T7/?e=a%40b.com&k=unsubscribe")!))
    }

    @Test(arguments: [
        ("news@mail.example.com", "https://www.example.com/leave"),
        ("news@example.com", "http://links.example.com/leave"),
        ("news@mail.example.co.uk", "https://example.co.uk/leave"),
        ("news@mail.abc.de", "https://abc.de/leave"),
    ])
    func anotherHostOfTheSendersSiteCounts(sender: String, link: String) {
        let html = #"<a href="\#(link)">Unsubscribe</a>"#
        #expect(Unsubscribe(footerOf: html, sender: sender) == .page(URL(string: link)!))
    }

    @Test(arguments: [
        // A newsletter forwarded or quoted from a personal address names the list's site, not the sender's.
        ("friend@gmail.com", "https://news.example.com/leave"),
        // Sharing only a country's second-level domain isn't sharing a site.
        ("shop@one.co.uk", "https://two.co.uk/leave"),
        ("news@example.com", "https://example.com.evil.test/leave"),
        ("news@example.com", "https://example.com@evil.test/leave"),
        // A link that carries a user name is no plain page, though its host is the sender's.
        ("news@example.com", "https://user:secret@example.com/leave"),
    ])
    func aLinkToAnotherSiteOffersNothing(sender: String, link: String) {
        #expect(Unsubscribe(footerOf: #"<a href="\#(link)">Unsubscribe</a>"#, sender: sender) == nil)
    }

    @Test(arguments: [
        #"<a href="https://example.com/a">Read more</a>"#,
        #"<a href="https://example.com/a">Why we never let our readers unsubscribe without a goodbye</a>"#,
        #"<a href="javascript:leave()">Unsubscribe</a>"#,
        #"<a href="mailto:leave@example.com">Unsubscribe</a>"#,
        #"<!-- <a href="https://example.com/a">Unsubscribe</a> -->"#,
        #"<a name="unsubscribe">Unsubscribe</a>"#,
        "Unsubscribe at https://example.com/a",
    ])
    func onlyAShortUnsubscribeLinkToAWebPageCounts(html: String) {
        #expect(Unsubscribe(footerOf: html, sender: "news@example.com") == nil)
    }

    @Test(arguments: [
        #"<a href='https://example.com/leave'><span style="x">Unsubscribe</span></a>"#,
        #"<A HREF="https://example.com/leave" target=_blank>UNSUBSCRIBE&nbsp;here</A>"#,
        #"<a class="f" href=https://example.com/leave>Click to unsubscribe.</a>"#,
        #"<a href=" https://example.com/leave ">Opt out</a>"#,
        #"<a href="https://example.com/leave">להסרה מרשימת התפוצה</a>"#,
        #"<a href="https://example.com/leave">Click here to unsubscribe from these emails.</a>"#,
    ])
    func theLinksWordsAndMarkupMayVary(html: String) {
        #expect(
            Unsubscribe(footerOf: html, sender: "news@example.com")
                == .page(URL(string: "https://example.com/leave")!))
    }

    @Test func theLastLinkIsTheFootersOne() {
        let html = """
            <a href="https://example.com/top">Unsubscribe</a> <p>News</p>
            <a href="https://example.com/footer">Unsubscribe</a>
            """
        #expect(
            Unsubscribe(footerOf: html, sender: "news@example.com")
                == .page(URL(string: "https://example.com/footer")!))
    }

    @Test func thousandsOfUnclosedLinksAreReadOnce() {
        let html = String(repeating: #"<a href="https://example.com/x">unsubscribe "#, count: 50_000)
        #expect(Unsubscribe(footerOf: html, sender: "news@example.com") == nil)
    }

    @Test func longLinksAreNotReadForTheirWords() {
        // Thousands of links opened inside one that closes at the very end, or one closing around a wall of markup.
        let nested = String(repeating: "<a href=x>", count: 100_000) + "unsubscribe</a>"
        let wrapped =
            #"<a href="https://example.com/x">"# + String(repeating: "<b>unsubscribe</b>", count: 100_000) + "</a>"
        for html in [nested, wrapped] {
            #expect(Unsubscribe(footerOf: html, sender: "news@example.com") == nil)
        }
    }

    @Test(arguments: [
        "Feedback-ID: 1:ses\r\n", "X-SES-Outgoing: 2026.11.30\r\n", "Precedence: bulk\r\n",
        "List-Id: <n.example.com>\r\n",
    ])
    func aMessageSentInBulkWithoutListHeadersTakesItsFootersLink(mark: String) {
        let message = Self.message(
            headers: mark, html: #"<p>Hi</p><a href="https://example.com/leave">Unsubscribe</a>"#)
        #expect(message.unsubscribe == .page(URL(string: "https://example.com/leave")!))
    }

    @Test func aMessagesListHeaderComesBeforeItsFooter() {
        let message = Self.message(
            headers: "List-Unsubscribe: <mailto:leave@example.com>\r\n",
            html: #"<a href="https://example.com/leave">Unsubscribe</a>"#)
        #expect(message.unsubscribe == .mail(Unsubscribe.Mailto(to: ["leave@example.com"])))
    }

    @Test(arguments: [
        // A colleague forwarding their company's newsletter: no bulk marks, and the link is on their own site.
        "",
        // A reply quoting a list's footer.
        "Feedback-ID: 1:ses\r\nIn-Reply-To: <first@example.com>\r\n",
    ])
    func personalMailCarryingAFooterOffersNothing(headers: String) {
        let message = Self.message(
            headers: headers,
            html: #"<p>FYI</p><blockquote><a href="https://example.com/leave">Unsubscribe</a></blockquote>"#)
        #expect(message.unsubscribe == nil)
    }

    private static func message(headers: String, html: String) -> Message {
        let raw = Data(
            """
            From: News <news@example.com>\r
            Subject: Weekly\r
            \(headers)Content-Type: text/html; charset=utf-8\r
            \r
            \(html)\r

            """.utf8)
        return Message(
            id: Message.ID(accountID: AccountID(rawValue: "a"), messageID: "m"), threadID: "t",
            mime: MIMEPart(parsing: raw), date: .distantPast, snippet: "", labelIDs: [])
    }
}
