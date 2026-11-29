import Foundation
import MailCore
import Testing

@testable import MailUI

private typealias Paragraph = RichText.Paragraph
private typealias Run = RichText.Run

/// A draft written in another mail app, or a sent message edited as new, opens in the editor as it reads there.
struct RichTextReadingTests {
    private func lines(_ html: String) -> [String] {
        RichText(html: html).paragraphs.map(\.text)
    }

    @Test func entitiesReadAsTheirCharacters() {
        #expect(
            lines("<div>Dana&#39;s &amp; Avi&rsquo;s&nbsp;plan &lt;v2&gt; &hearts; &#x5E9;</div>") == [
                "Dana's & Avi’s\u{A0}plan <v2> ♥ ש"
            ])
    }

    @Test func aLinksAddressIsReadWithItsEntitiesDecoded() {
        let text = RichText(html: "<div><a href='https://example.com/?a=1&amp;b=2'>link</a></div>")
        #expect(
            text.paragraphs == [Paragraph(runs: [Run(text: "link", link: URL(string: "https://example.com/?a=1&b=2"))])]
        )
    }

    @Test func styleSheetsScriptsCommentsAndTheHeadHoldNoWords() {
        let html = """
            <html><head><title>Draft</title><style>p { margin: 0 }</style></head>\
            <body><!-- a comment --><style>.x{}</style><script>alert(1)</script><div>Hello</div></body></html>
            """
        #expect(lines(html) == ["Hello"])
    }

    @Test func lineBreaksSplitParagraphsAndTwoInARowLeaveAnEmptyLine() {
        #expect(lines("Hello<br>World<br><br>Bye") == ["Hello", "World", "", "Bye"])
        #expect(lines("<div>Hello<br>World</div><br><div>Bye</div>") == ["Hello", "World", "", "Bye"])
    }

    @Test func aBreakThatOnlyHoldsABlockOpenAddsNoLine() {
        #expect(lines("<div>Hello</div><div><br></div><div>World<br></div><p><br/></p>") == ["Hello", "", "World", ""])
    }

    @Test func aBlockThatWrapsOthersIsNotALineOfItsOwn() {
        let text = RichText(html: #"<div dir="rtl"><div>שלום</div><div>עולם</div></div><div></div><div>סוף</div>"#)
        #expect(text.paragraphs.map(\.text) == ["שלום", "עולם", "סוף"])
        #expect(text.paragraphs.map(\.direction) == [.rightToLeft, .auto, .auto])
    }

    @Test func wordsAfterABlockStartTheirOwnParagraph() {
        #expect(lines("<p>Hello</p>World<h2>Title</h2>Bye") == ["Hello", "World", "Title", "Bye"])
    }

    @Test func wordsStraightInsideAQuoteOrListAreQuotedAndListed() {
        let text = RichText(html: "Before<blockquote>quoted</blockquote>after<ul><li>item</li></ul>")
        #expect(
            text.paragraphs == [
                Paragraph(runs: [Run(text: "Before")]),
                Paragraph(quoteLevel: RichText.QuoteLevel(rawValue: 1), runs: [Run(text: "quoted")]),
                Paragraph(runs: [Run(text: "after")]),
                Paragraph(block: .bulleted, runs: [Run(text: "item")]),
            ])
    }

    /// Outlook lays its HTML out on lines; the line ends are not the message's.
    @Test func theSourcesOwnLineBreaksAndIndentationAreNotText() {
        let html = """
            <html>\r
            <head>\r
            <meta http-equiv="Content-Type" content="text/html; charset=utf-8">\r
            <style type="text/css" style="display:none;"> P {margin-top:0;margin-bottom:0;} </style>\r
            </head>\r
            <body dir="ltr">\r
            <div class="elementToProof" style="font-family: Aptos">\r
                Hello <b>big</b>\r
                world</div>\r
            <div class="elementToProof">Bye</div>\r
            </body>\r
            </html>\r

            """
        let text = RichText(html: html)
        #expect(text.paragraphs.map(\.text) == ["Hello big world", "Bye"])
    }

    @Test func spacesTypedInALineAreKept() {
        let text = RichText([Paragraph(runs: [Run(text: "  two  spaces "), Run(text: " bold ", styles: [.bold])])])
        #expect(RichText(html: text.html) == text)
    }

    @Test func aDirectionIsReadHoweverItIsQuoted() {
        #expect(
            RichText(html: "<p dir='rtl'>שלום</p><p dir=RTL>עולם</p>").paragraphs.map(\.direction) == [
                .rightToLeft, .rightToLeft,
            ])
    }
}
