import Foundation
import Testing

@testable import MailCore

/// A message's HTML as a reply or forward carries it, and as a saved draft's is taken apart again.
struct QuotedHTMLTests {
    @Test func styleSheetsAreTakenOutButForTheOnesComments() {
        let html = """
            <STYLE type="text/css">p{margin:0}</Style><p>one</p><!--[if mso]><style>.x{display:none}</style><![endif]-->\
            <style>b{color:red}</style ><p>two</p><style>never closed
            """
        let (sheets, rest) = QuotedHTML.takingStyleSheets(from: html)
        #expect(sheets == "<STYLE type=\"text/css\">p{margin:0}</Style><style>b{color:red}</style >")
        #expect(
            rest == "<p>one</p><!--[if mso]><style>.x{display:none}</style><![endif]--><p>two</p><style>never closed")
    }

    /// A newsletter's Outlook-only sheet, inside a conditional comment, must not be switched on for every reader.
    @Test func aForwardKeepsTheHeadsSheetsAndLeavesOutlooksInTheirComment() {
        let page = """
            <html><head><!--[if mso]><style>table{border-collapse:collapse}</style><![endif]-->\
            <style>p{margin:0}</style></head><body><p>Hi</p></body></html>
            """
        #expect(QuotedHTML.content(of: page, keepingStyleSheets: true) == "<style>p{margin:0}</style><p>Hi</p>")
    }

    @Test func aReplyLeavesOutEverySheetWhereverItIs() {
        let page =
            "<html><head><style>p{margin:0}</style></head><body dir=rtl><style>*{color:red}</style><p>Hi</p></body></html>"
        #expect(QuotedHTML.content(of: page, keepingStyleSheets: false) == "<div dir=\"rtl\"><p>Hi</p></div>")
        #expect(
            QuotedHTML.content(of: "<style>*{color:red}</style><p>Hi</p>", keepingStyleSheets: false) == "<p>Hi</p>")
    }

    /// Words below the quote or between its lines are the writer's to edit, so nothing is set apart as a quote.
    @Test(arguments: [
        "<div class=\"moz-cite-prefix\">On Monday, Dana wrote:</div><blockquote type=\"cite\">old</blockquote>My answer",
        "<div>Hi</div><div class=\"gmail_quote\"><blockquote class=\"gmail_quote\">old</blockquote></div>"
            + "<div><br></div><div class=\"gmail_signature\">Dana Levi</div>",
        "<blockquote type=\"cite\">first point</blockquote><div>Agreed.</div><blockquote type=\"cite\">second</blockquote>",
        "<div>Look:</div><blockquote class=\"gmail_quote\">quoted</blockquote><img src=\"cid:chart\">",
    ])
    func aMessageWrittenOnBelowItsQuoteIsEditedWhole(html: String) {
        let (written, quote) = QuotedHTML.split(html)
        #expect(written == html)
        #expect(quote == nil)
    }

    @Test func emptyMarkupAfterTheQuoteStaysWithIt() {
        let html = "<div dir=\"ltr\">Hi<br><div class=\"gmail_quote\"><div>old</div></div><br>\n</div>&nbsp;"
        let (written, quote) = QuotedHTML.split(html)
        #expect(written == "<div dir=\"ltr\">Hi")
        #expect(quote == "<div class=\"gmail_quote\"><div>old</div></div><br>\n</div>&nbsp;")
    }

    @Test func aStyleSheetInTheQuoteGoesToTheHeadOfWhatIsWritten() {
        let draft = Draft(
            accountID: AccountID(rawValue: "a"), body: MessageBody(html: "<div>Hi</div>", plain: "Hi"),
            quote: MessageBody(
                html: "<style>p{margin:0}</style><!--[if mso]><style>.o{}</style><![endif]--><p>old</p>", plain: "old"))
        #expect(
            MIMEWriter.html(draft)
                == "<!doctype html><html><head><meta charset=\"utf-8\"><style>p{margin:0}</style></head><body>"
                + "<div>Hi</div><br><!--[if mso]><style>.o{}</style><![endif]--><p>old</p></body></html>")
    }
}
