import Foundation
import Testing

@testable import MailCore

struct MIMEParserTests {
    private func parse(_ lines: [String]) -> MIMEPart {
        MIMEPart(parsing: Data(lines.joined(separator: "\r\n").utf8))
    }

    /// Mixed, with an alternative body, a Hebrew-named PDF and an inline image, as Apple Mail sends.
    private static let mixed = [
        "From: =?UTF-8?B?16nXnNeV150=?= <dana@example.com>",
        "Subject: Report",
        "Content-Type: multipart/mixed;",
        "\tboundary=\"outer\"",
        "MIME-Version: 1.0",
        "",
        "This is a multi-part message in MIME format.",
        "--outer",
        "Content-Type: multipart/alternative; boundary=inner",
        "",
        "--inner",
        "Content-Type: text/plain; charset=utf-8",
        "Content-Transfer-Encoding: quoted-printable",
        "",
        "caf=C3=A9 and a long line that wraps=",
        " here",
        "--inner",
        "Content-Type: text/html; charset=\"utf-8\"",
        "Content-Transfer-Encoding: base64",
        "",
        "PHAgZGlyPSJhdXRvIj7Xqdec15XXnTwvcD4=",
        "--inner--",
        "",
        "--outer",
        "Content-Type: application/pdf",
        "Content-Disposition: attachment;",
        " filename*=utf-8''%D7%93%D7%95%D7%97.pdf",
        "Content-Transfer-Encoding: base64",
        "",
        "JVBERi0xLjQg",
        "ZmFrZQ==",
        "--outer",
        "Content-Type: image/png; name=\"logo.png\"",
        "Content-ID: <logo@x>",
        "Content-Disposition: inline",
        "Content-Transfer-Encoding: base64",
        "",
        "iVBORw==",
        "--outer--",
        "epilogue",
    ]

    @Test func partsAreNumberedLikeIMAPSections() {
        let message = parse(Self.mixed)
        #expect(message.partID == "")
        #expect(message.mimeType == "multipart/mixed")
        #expect(message.parts.map(\.partID) == ["1", "2", "3"])
        #expect(message.parts[0].parts.map(\.partID) == ["1.1", "1.2"])
        #expect(message.header("from") == #""שלום" <dana@example.com>"#, "headers are decoded, a name as one name")
    }

    @Test func transferEncodingsAreUndone() {
        let message = parse(Self.mixed)
        let alternative = message.parts[0]
        #expect(alternative.parts[0].data == Data("café and a long line that wraps here".utf8))
        #expect(alternative.parts[1].data == Data(#"<p dir="auto">שלום</p>"#.utf8))
        #expect(message.parts[1].data == Data("%PDF-1.4 fake".utf8))
    }

    /// The start of a message that IMAP fetches for a snippet can end inside an escape or a soft line break.
    @Test(arguments: ["=", "=C", "=\r"])
    func quotedPrintableCutShortLeavesOutTheCutEscape(tail: String) {
        let message = MIMEPart(
            parsing: Data("Content-Transfer-Encoding: quoted-printable\r\n\r\ncaf=C3=A9\(tail)".utf8))
        #expect(message.data == Data("café".utf8))
    }

    @Test func anEmptyMessageHasNoBodyAndNoAttachments() {
        let (body, attachments) = MIMEPart.empty.content()
        #expect(body == MessageBody())
        #expect(attachments.isEmpty)
    }

    @Test func contentReadsTheBodyAndAttachments() throws {
        let (body, attachments) = parse(Self.mixed).content()
        #expect(body.html == #"<p dir="auto">שלום</p>"#)
        #expect(body.plain == "café and a long line that wraps here")
        try #require(attachments.map(\.id) == ["2", "3"])
        #expect(attachments[0].filename == "דוח.pdf")
        #expect(attachments[0].mimeType == "application/pdf")
        #expect(attachments[0].size == 13)
        #expect(attachments[1].contentID == "logo@x")
        #expect(!attachments[1].isInline, "the body doesn't show it, so it is a file to list")
        #expect(attachments[1].filename == "logo.png")
    }

    @Test func aHeaderFoldedRightAfterItsColonStartsWithItsFirstWord() {
        let message = parse(["Subject:", " Quarterly", " plan", "Message-ID:", "\t<m1@example.com>", "", "Hi"])
        #expect(message.header("Subject") == "Quarterly plan")
        #expect(message.header("Message-ID") == "<m1@example.com>")
    }

    /// In UTF-7 a `+` starts a run of other letters; a header of plain ASCII is read as it is written.
    @Test func plainHeadersAreNotReadInTheBodysCharset() {
        let message = parse([
            "Date: Mon, 1 Jan 2026 10:00:00 +0200", "Message-ID: <a+b-c@example.com>",
            "Content-Type: text/plain; charset=utf-7", "", "Hi",
        ])
        #expect(message.header("Date") == "Mon, 1 Jan 2026 10:00:00 +0200")
        #expect(message.header("Message-ID") == "<a+b-c@example.com>")
    }

    @Test func anAttachedMessageIsNamedFromItsHeadersAlone() {
        let attached =
            "Subject: Plan\r\nContent-Type: multipart/mixed; boundary=x\r\n\r\n--x\r\nSubject: Not this\r\n\r\n"
        #expect(MIMEPart.header("Subject", ofMessage: Data(attached.utf8)) == "Plan")
        #expect(MIMEPart.header("Subject", ofMessage: Data("no headers here".utf8)) == nil)
    }

    @Test func aSinglePartMessageIsPartOne() {
        let message = parse([
            "Subject: Hi", "Content-Type: text/plain; charset=windows-1255", "", "\u{5E9}", "",
        ])
        #expect(message.partID == "1")
        #expect(message.mimeType == "text/plain")
        #expect(message.charset == "windows-1255")
        #expect(message.content().body.plain == "\u{5E9}", "the line break ending the message isn't content")
    }

    @Test func aQuotedCharsetDecodesItsBytes() {
        var raw = Data("Content-Type: text/plain; charset=\"ISO-8859-1\"; format=flowed\r\n\r\ncaf".utf8)
        raw.append(0xE9)
        let message = MIMEPart(parsing: raw)
        #expect(message.charset == "ISO-8859-1")
        #expect(message.content().body.plain == "café")
    }

    @Test func aLineThatOnlyStartsWithTheBoundaryIsContent() {
        let message = parse([
            "Content-Type: multipart/mixed; boundary=b", "", "--b", "Content-Type: text/plain", "",
            "--bold claim", "--b--",
        ])
        #expect(message.parts.count == 1)
        #expect(message.parts[0].data == Data("--bold claim".utf8))
    }

    @Test func base64CutShortDecodesWhatItHas() {
        // "שלום עולם" is 16 bytes, so 24 characters of base64; 21 of them end one character into a quantum.
        let message = parse([
            "Content-Type: text/plain; charset=utf-8", "Content-Transfer-Encoding: base64", "", "16nXnNeV150g16LXldec1",
        ])
        #expect(message.content().body.plain == "שלום עול")
    }

    @Test func aMessageWithoutContentTypeIsPlainText() {
        let message = MIMEPart(parsing: Data("Subject: x\n\nhello\n".utf8))
        #expect(message.mimeType == "text/plain")
        #expect(message.content().body.plain == "hello")
    }

    @Test func rfc2231ContinuationsAreJoined() {
        let value = HeaderValue(
            #"attachment; filename*0*=utf-8''%D7%93%D7%95; filename*1*=%D7%97; filename*2=".pdf"; size=13"#)
        #expect(value.value == "attachment")
        #expect(value.parameters["filename"] == "דוח.pdf")
        #expect(value.parameters["size"] == "13")
        #expect(HeaderValue(#"text/plain; name="a;b \"c\".txt""#).parameters["name"] == #"a;b "c".txt"#)
        // A backslash escapes only inside quotes, so outside them the semicolon after it still splits.
        #expect(HeaderValue(#"text/plain; a=x\; b=y"#).parameters == ["a": #"x\"#, "b": "y"])
    }

    @Test func aMultipartWithoutABoundaryReadsAsItsText() {
        let message = parse(["Content-Type: multipart/alternative", "", "Hello"])
        #expect(message.partID == "1")
        #expect(message.content().body.plain == "Hello")
    }

    /// Senders that encode a body in pieces pad each piece, and relays add stray characters.
    @Test(arguments: ["aGVsbG8=\r\nIHdvcmxk", "aGVs!bG8gd29ybGQ", "aGVsbG8gd29ybGQ=\r\n\r\n"])
    func base64ReadsPastPaddingAndStrayCharacters(encoded: String) {
        let message = MIMEPart(parsing: Data("Content-Transfer-Encoding: BASE64 (binary)\r\n\r\n\(encoded)".utf8))
        #expect(message.data == Data("hello world".utf8))
    }

    @Test func quotedPrintableJoinsLinesPastPaddingAndKeepsAStrayEqualsSign() {
        let message = MIMEPart(
            parsing: Data("Content-Transfer-Encoding: quoted-printable\r\n\r\na= \t\r\nb 1=+A2 =3D c=3d".utf8))
        #expect(message.data == Data("ab 1=+A2 = c=".utf8))
    }

    @Test func headerBytesOutsideASCIIAreReadInTheMessagesCharsetLineByLine() {
        // "caf\u{E9}\u{85}" in Windows-1252: the 0x85 is an ellipsis there, and a line break (NEL) in Latin-1.
        var raw = Data("Subject: caf".utf8)
        raw.append(contentsOf: [0xE9, 0x85])
        raw.append(Data("\r\nX-Next: yes\r\nContent-Type: text/plain; charset=windows-1252\r\n\r\nHi".utf8))
        let message = MIMEPart(parsing: raw)
        #expect(message.header("Subject") == "café…")
        #expect(message.header("X-Next") == "yes")
    }

    @Test func aCutOffMultipartKeepsItsLastPart() {
        let message = parse([
            "Content-Type: multipart/mixed; boundary=b", "", "--b", "Content-Type: text/plain", "", "partial",
        ])
        #expect(message.parts.count == 1)
        #expect(message.parts[0].data == Data("partial".utf8))
    }
}
