import Foundation
import Testing

@testable import MailCore

/// Mail written to make its reader slow or to crash it. Each of these took most of a minute, or the stack, before
/// its reader was made to pass over the text once.
@Suite(.timeLimit(.minutes(1)))
struct HostileMailTests {
    private static func repeated(_ piece: String, _ count: Int = 40_000) -> String {
        String(repeating: piece, count: count)
    }

    @Test(arguments: [
        repeated("<body "), repeated("<style>"), repeated("<div class=\""), repeated("<html "), repeated("<!--"),
        repeated("<blockquote type=cite>"), repeated("<head>"), repeated("<a ") + ">",
    ])
    func quotingMarkupThatNeverClosesTakesNoLongerThanItsLength(html: String) {
        _ = QuotedHTML.content(of: html, keepingStyleSheets: true)
        _ = QuotedHTML.content(of: html, keepingStyleSheets: false)
        _ = QuotedHTML.split(html)
        _ = HTMLEntities.shownMarkup(of: html)
        let draft = Draft(accountID: AccountID(rawValue: "a"), quote: MessageBody(html: html, plain: ""))
        #expect(MIMEWriter.html(draft).utf8.count >= 60)
    }

    @Test(arguments: [
        repeated("\"", 20_000), repeated("(", 20_000), repeated("<", 20_000), repeated("\"a\" <", 10_000),
        repeated("(a) \"", 10_000), repeated("=?UTF-8?B?16k=?= \"", 10_000),
    ])
    func addressHeadersOfMarksThatNeverCloseTakeNoLongerThanTheirLength(header: String) {
        #expect(Contact.list(parsing: header).count <= header.count)
        #expect(!EncodedWords.decodeAddresses(header).isEmpty)
    }

    @Test func aPictureNamedAThousandTimesIsFoundOnce() {
        let html = Self.repeated("<img src=\"cid:a@x\"> cid:", 20_000)
        #expect(InlineImages.contentIDs(shownIn: html) == ["a@x"])
    }

    /// Real mail nests a handful of multiparts; one nested without end is read as text where it gets too deep.
    @Test func multipartsNestedWithoutEndAreReadAsTextBelowTheDeepestRealMailGoes() {
        let depth = 5000
        var raw = ""
        for level in 0..<depth { raw += "Content-Type: multipart/mixed; boundary=b\(level)\r\n\r\n--b\(level)\r\n" }
        raw += "Content-Type: text/plain\r\n\r\nbottom\r\n"
        var part = MIMEPart(parsing: Data(raw.utf8))
        var levels = 0
        while let inner = part.parts.first {
            part = inner
            levels += 1
        }
        #expect(levels == 32)
        #expect(part.mimeType == "text/plain")
        #expect(part.content().body.plain?.contains("bottom") == true)
    }
}
