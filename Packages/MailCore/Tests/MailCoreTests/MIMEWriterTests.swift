import Foundation
import Testing

@testable import MailCore

struct MIMEWriterTests {
    private let draft = Draft(
        accountID: AccountID(rawValue: "a"),
        to: [Contact(name: "Dana Levi", address: "dana@example.com"), Contact(name: "יעל כהן", address: "y@x.il")],
        bcc: [Contact(name: nil, address: "hidden@example.com")],
        subject: "Re: סיכום פגישה",
        body: MessageBody(html: "<div dir=\"auto\">Thanks!</div>", plain: "Thanks!"),
        quote: MessageBody(html: "<blockquote>old</blockquote>", plain: "> old"),
        threadID: "t1", inReplyTo: "m2@example.com", references: ["m1@example.com", "<m2@example.com>"])

    private func written(_ draft: Draft, from: Contact = Contact(name: "Tester, QA", address: "me@example.com"))
        -> String
    {
        String(
            decoding: MIMEWriter.message(
                for: draft, from: from, date: Date(timeIntervalSince1970: 0), in: .gmt, messageID: "id1@goodmail.app",
                boundary: "B"),
            as: UTF8.self)
    }

    /// The message as a mail app reads it back from its drafts, where the Bcc header is still on it.
    private func read(_ text: String) -> Message {
        Message(
            id: Message.ID(accountID: AccountID(rawValue: "a"), messageID: "m"), threadID: "t",
            mime: MIMEPart(parsing: Data(text.utf8)), date: Date(timeIntervalSince1970: 0), snippet: "",
            labelIDs: [SystemLabel.draft])
    }

    private func headerLines(_ text: String) -> [String] {
        text.components(separatedBy: "\r\n\r\n")[0].components(separatedBy: "\r\n")
    }

    /// Every mail app writes the time where it was sent, with its offset; a reader shows it in its own zone.
    @Test(arguments: [
        ("America/Chicago", "Date: Sat, 28 Nov 2026 21:36:08 -0600"),
        ("Asia/Jerusalem", "Date: Sun, 29 Nov 2026 05:36:08 +0200"),
        ("Asia/Kolkata", "Date: Sun, 29 Nov 2026 09:06:08 +0530"),
    ])
    func theDateIsWrittenInTheWritersTimeZone(zone: String, header: String) throws {
        let raw = MIMEWriter.message(
            for: draft, from: Contact(name: nil, address: "me@example.com"),
            date: Date(timeIntervalSince1970: 1_795_923_368), in: try #require(TimeZone(identifier: zone)),
            messageID: "id1@goodmail.app")
        let text = String(decoding: raw, as: UTF8.self)
        #expect(text.contains(header + "\r\n"))
        // The same moment, read back in any zone.
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "'Date: 'EEE, dd MMM yyyy HH:mm:ss Z"
        #expect(parser.date(from: header) == Date(timeIntervalSince1970: 1_795_923_368))
    }

    @Test func headersAreAsciiAndThreaded() {
        let headers = written(draft).components(separatedBy: "\r\n\r\n")[0]
        #expect(headers.unicodeScalars.allSatisfy { $0.isASCII })
        #expect(headers.contains("From: \"Tester, QA\" <me@example.com>"))
        #expect(headers.contains("Date: Thu, 01 Jan 1970 00:00:00 +0000"))
        #expect(headers.contains("To: Dana Levi <dana@example.com>, =?UTF-8?B?"))
        #expect(headers.contains("Bcc: hidden@example.com"))
        #expect(headers.contains("In-Reply-To: <m2@example.com>"))
        #expect(headers.contains("References: <m1@example.com> <m2@example.com>"))
        #expect(headers.contains("Message-ID: <id1@goodmail.app>"))
        #expect(headers.contains("X-Goodmail-Message-ID: <id1@goodmail.app>"), "for a service that replaces the first")
        #expect(headers.hasSuffix("Content-Type: multipart/alternative;\r\n boundary=\"B-alt\""))
    }

    @Test func whatIsWrittenReadsBackAsItWas() {
        var draft = draft
        draft.cc = [Contact(name: "Cohen, Yael \"Yaeli\"", address: "yael@example.co.il")]
        draft.subject = "Re: סיכום פגישה 👨‍👩‍👧‍👦 " + String(repeating: "ועוד ", count: 30)
        draft.body = MessageBody(
            html: "<div dir=\"rtl\">שלום = עולם</div>", plain: "שלום = עולם\n\nFrom now on\n.\ntrailing space \n")
        let message = read(written(draft, from: Contact(name: "אני", address: "me@example.com")))
        #expect(message.from == Contact(name: "אני", address: "me@example.com"))
        #expect(message.to == draft.to)
        #expect(message.cc == draft.cc)
        #expect(message.bcc == draft.bcc)
        #expect(message.subject == draft.subject.trimmingCharacters(in: .whitespaces))
        #expect(message.internetMessageID == "id1@goodmail.app")
        #expect(message.references == ["m1@example.com", "m2@example.com"])
        #expect(message.body.plain == "שלום = עולם\r\n\r\nFrom now on\r\n.\r\ntrailing space \r\n\r\n\r\n> old")
        #expect(message.body.html == MIMEWriter.html(draft))
        #expect(message.attachments.isEmpty)
    }

    /// RFC 5322 lets a line run to 998 characters and asks for 78; RFC 2047 gives a line with an encoded word 76.
    @Test func noLineOfAMessageToManyPeopleLateInALongThreadRunsLong() {
        var draft = draft
        draft.to = (1...60).map {
            Contact(
                name: $0.isMultiple(of: 2) ? "נמען מספר \($0)" : "Recipient \($0)", address: "person\($0)@example.com")
        }
        draft.references = (1...80).map { "message-\($0)-0123456789abcdef@mail.example.com" }
        draft.subject = String(repeating: "A long subject that goes on ", count: 20)
        draft.body = MessageBody(
            html: "<div>" + String(repeating: "long ", count: 400) + "</div>",
            plain: String(repeating: "long ", count: 400))
        let text = written(draft)
        #expect(text.components(separatedBy: "\r\n").allSatisfy { $0.count <= 76 })
        let message = read(text)
        #expect(message.to == draft.to)
        #expect(message.references == draft.references)
        #expect(message.subject == draft.subject.trimmingCharacters(in: .whitespaces))
        #expect(message.body.plain == String(repeating: "long ", count: 400) + "\r\n\r\n> old")
    }

    @Test func aSubjectOfOneEndlessWordStillFitsItsLines() {
        var draft = draft
        draft.subject = "https://example.com/" + String(repeating: "a", count: 1200)
        let text = written(draft)
        #expect(headerLines(text).allSatisfy { $0.count <= 76 })
        #expect(read(text).subject == draft.subject)
    }

    /// The joiner inside a family emoji, Persian's zero-width non-joiner and the marks that set a line's direction
    /// are "format" characters, which Foundation counts among the control characters.
    @Test(arguments: ["👨‍👩‍👧‍👦 trip", "می‌خواهم", "\u{200F}שלום (draft)\u{200F}"])
    func charactersThatShapeTheTextAroundThemSurviveInASubjectAndAName(text: String) {
        var draft = draft
        draft.subject = text
        draft.to = [Contact(name: text, address: "dana@example.com")]
        let message = read(written(draft))
        #expect(message.subject == text)
        #expect(message.to == draft.to)
    }

    @Test func aHeaderValueCannotStartAnotherHeader() {
        var draft = draft
        draft.subject = "Plan\r\nBcc: thief@example.com\u{2028}Bcc: thief@example.com\u{85}Bcc: thief@example.com"
        draft.inReplyTo = "m2@example.com>\r\nBcc: <thief@example.com"
        draft.to = [Contact(name: "Dana\r\nBcc: thief@example.com", address: "dana@example.com")]
        draft.bcc = []
        #expect(!headerLines(written(draft)).contains { $0.hasPrefix("Bcc:") })
    }

    @Test func bccSurvivesWritingAndReadingTheHeaderBack() throws {
        var draft = draft
        draft.cc = [Contact(name: nil, address: "avi@example.com")]
        draft.bcc = [
            Contact(name: "Cohen, Yael", address: "yael@example.co.il"),
            Contact(name: nil, address: "boss@example.com"),
        ]
        let message = read(written(draft))
        #expect(message.bcc == draft.bcc)
        #expect(message.cc == draft.cc)

        draft.bcc = []
        #expect(!written(draft).contains("Bcc:"))
    }

    @Test func encodedWordsStayShortAndNeverSplitACodePoint() throws {
        let long = String(repeating: "שלום עולם 👨‍👩‍👧‍👦 ", count: 8)
        let words = MIMEWriter.encodedWords(long)
        #expect(words.allSatisfy { $0.count <= 75 })
        let decoded = try words.map { word in
            let base64 = word.dropFirst("=?UTF-8?B?".count).dropLast(2)
            let bytes = try #require(Data(base64Encoded: String(base64)))
            return try #require(String(data: bytes, encoding: .utf8), "a word holds whole code points")
        }
        #expect(decoded.joined() == long)
    }

    /// Mostly-ASCII text goes as quoted-printable, which reads in the source and passes filters that distrust a
    /// base64 body; text that is mostly anything else goes as base64, which is far shorter for it.
    @Test func textIsEncodedTheShorterReadableWay() {
        let english = written(draft).components(separatedBy: "--B-alt")
        #expect(english.count == 4, "preamble, plain, html, closing")
        #expect(
            english[1]
                == "\r\nContent-Type: text/plain; charset=\"UTF-8\"\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n"
                + "Thanks!\r\n\r\n> old\r\n")
        #expect(english[2].contains("<!doctype html><html><head><meta charset=3D\"utf-8\"></head><body>"))
        #expect(read(written(draft)).body.html == MIMEWriter.html(draft))

        var hebrew = draft
        hebrew.body = MessageBody(
            html: "<div dir=\"rtl\">שלום לכולם, מה שלומכם היום?</div>", plain: "שלום לכולם, מה שלומכם היום?")
        hebrew.quote = nil
        let parts = written(hebrew).components(separatedBy: "--B-alt")
        #expect(parts[1].contains("Content-Transfer-Encoding: base64\r\n\r\n"))
        #expect(read(written(hebrew)).body.plain == "שלום לכולם, מה שלומכם היום?")
    }

    @Test(arguments: [
        "", "a", "tab\there", "ends in space ", "ends in tab\t", "From the start", ".", "..", "a=b",
        String(repeating: "x", count: 75), String(repeating: "x", count: 76), String(repeating: "x", count: 77),
        String(repeating: "é", count: 40), String(repeating: "x", count: 74) + "é",
        String(repeating: "x", count: 75) + " ",
        String(repeating: "word ", count: 100),
    ])
    func quotedPrintableLinesReadBackAndFit(line: String) throws {
        let lines = QuotedPrintable.lines(of: Array(line.utf8))
        #expect(lines.allSatisfy { $0.count <= 76 })
        #expect(lines.allSatisfy { $0.last != " " && $0.last != "\t" }, "relays trim white space at a line's end")
        #expect(!lines.contains { $0.hasPrefix("From ") || $0 == "." })
        let part = MIMEPart(
            parsing: Data(
                ("Content-Transfer-Encoding: quoted-printable\r\n\r\n" + lines.joined(separator: "\r\n")).utf8))
        #expect(part.data == Data(line.utf8))
    }

    @Test func filesGoInAMixedPartAfterTheText() throws {
        var draft = draft
        let pdf = Data((0..<200).map { UInt8($0 % 256) })
        let longName = String(repeating: "סיכום פגישה ", count: 12) + ".txt"
        draft.attachments = [
            DraftAttachment(filename: "Report Q3.pdf", mimeType: "application/pdf", data: pdf),
            DraftAttachment(filename: "סיכום.txt", mimeType: "text/plain", data: Data("hi".utf8)),
            DraftAttachment(filename: longName, mimeType: "not a type", data: Data("hi".utf8)),
        ]
        let text = written(draft)
        #expect(text.unicodeScalars.allSatisfy { $0.isASCII })
        #expect(text.components(separatedBy: "\r\n").allSatisfy { $0.count <= 76 })
        #expect(
            text.components(separatedBy: "\r\n\r\n")[0].hasSuffix(
                "Content-Type: multipart/mixed;\r\n boundary=\"B-mix\""))

        let parts = text.components(separatedBy: "--B-mix\r\n")
        #expect(parts.count == 5, "preamble, the text, three files")
        #expect(parts[1].hasPrefix("Content-Type: multipart/alternative;\r\n boundary=\"B-alt\""))
        #expect(parts[1].contains("--B-alt--"))
        #expect(parts[2].contains("Content-Type: application/pdf;\r\n name=\"Report Q3.pdf\""))
        #expect(parts[2].contains("Content-Disposition: attachment;\r\n filename=\"Report Q3.pdf\""))
        // Outlook reads the name from `name`, in encoded words; the standard's place is `filename*`.
        #expect(parts[3].contains("name=\"=?UTF-8?B?16HXmdeb15XXnS50eHQ=?=\""))
        #expect(parts[3].contains("filename*=UTF-8''%D7%A1%D7%99%D7%9B%D7%95%D7%9D.txt"))
        #expect(parts[4].contains("Content-Type: application/octet-stream;"))
        #expect(parts[4].contains("filename*0*=UTF-8''%D7%A1"))
        #expect(parts[4].contains(";\r\n filename*1*=%"))
        #expect(text.hasSuffix("--B-mix--\r\n"))

        let message = read(text)
        #expect(message.attachments.map(\.filename) == ["Report Q3.pdf", "סיכום.txt", longName])
        #expect(message.attachments.map(\.size) == [200, 2, 2])
        #expect(message.attachments.allSatisfy { !$0.isInline })
        #expect(message.body.plain == "Thanks!\r\n\r\n> old")
    }

    @Test func picturesTheQuoteShowsGoInsideTheMessageBesideItsHTML() throws {
        var draft = draft
        draft.quote = MessageBody(
            html: "<blockquote><img src=\"cid:Logo@Example\">old</blockquote>", plain: "> old")
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        draft.inlineImages = [
            DraftAttachment(
                filename: "logo.png", mimeType: "image/png", content: .data(png), contentID: "Logo@Example"),
            DraftAttachment(filename: "gone.png", mimeType: "image/png", content: .data(png), contentID: "not-shown"),
            DraftAttachment(
                filename: "odd.png", mimeType: "image/png", content: .data(png), contentID: "a b>\r\nBcc: x"),
            DraftAttachment(
                filename: "unfetched.png", mimeType: "image/png",
                content: .forwarded(
                    Attachment(id: "2", filename: "unfetched.png", mimeType: "image/png", size: 4, contentID: "x"),
                    in: Message.ID(accountID: AccountID(rawValue: "a"), messageID: "m")),
                contentID: "Logo@Example"),
        ]
        draft.attachments = [DraftAttachment(filename: "plan.pdf", mimeType: "application/pdf", data: Data("pdf".utf8))]
        let text = written(draft)
        let mime = MIMEPart(parsing: Data(text.utf8))
        #expect(mime.mimeType == "multipart/mixed")
        #expect(mime.parts.map(\.mimeType) == ["multipart/alternative", "application/pdf"])
        #expect(mime.parts[0].parts.map(\.mimeType) == ["text/plain", "multipart/related"])
        let related = mime.parts[0].parts[1]
        #expect(related.header("Content-Type")?.contains("type=\"text/html\"") == true)
        #expect(related.parts.map(\.mimeType) == ["text/html", "image/png"])
        #expect(related.parts[1].header("Content-ID") == "<Logo@Example>")
        #expect(related.parts[1].header("Content-Disposition")?.hasPrefix("inline") == true)
        #expect(related.parts[1].data == png)

        let message = read(text)
        #expect(message.attachments.map(\.filename) == ["logo.png", "plan.pdf"])
        #expect(message.attachments.map(\.isInline) == [true, false])
    }

    @Test func aMessageWithNoPictureToShowHasNoRelatedPart() {
        var draft = draft
        draft.inlineImages = [
            DraftAttachment(filename: "logo.png", mimeType: "image/png", content: .data(Data([1])), contentID: "logo")
        ]
        #expect(MIMEPart(parsing: Data(written(draft).utf8)).parts.map(\.mimeType) == ["text/plain", "text/html"])
    }

    @Test func aForwardedMessagesStyleSheetsGoInTheHead() {
        var draft = draft
        draft.quote = MessageBody(
            html:
                "<div class=\"gmail_quote\"><style>p { margin: 0 }</style><STYLE type=\"text/css\">a{}</STYLE><p>old</p></div>"
        )
        #expect(
            MIMEWriter.html(draft)
                == "<!doctype html><html><head><meta charset=\"utf-8\"><style>p { margin: 0 }</style>"
                + "<STYLE type=\"text/css\">a{}</STYLE></head><body><div dir=\"auto\">Thanks!</div><br>"
                + "<div class=\"gmail_quote\"><p>old</p></div></body></html>")
    }

    @Test func draftsSavedBeforeAttachmentsOrQuotedPicturesStillDecode() throws {
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(draft)) as! [String: Any]
        json["attachments"] = nil
        json["inlineImages"] = nil
        let decoded = try JSONDecoder().decode(Draft.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded == draft)
    }

    @Test func aQuotedPictureKeepsItsContentIDWhenTheDraftIsSaved() throws {
        var draft = draft
        draft.inlineImages = [
            DraftAttachment(filename: "logo.png", mimeType: "image/png", content: .data(Data([1])), contentID: "logo")
        ]
        #expect(try JSONDecoder().decode(Draft.self, from: JSONEncoder().encode(draft)) == draft)
    }

    private func attaching(_ raw: Data) -> String {
        var draft = draft
        draft.attachments = [DraftAttachment(filename: "Plan.eml", mimeType: "message/rfc822", data: raw)]
        return written(draft)
    }

    @Test func aMessageAttachedWholeGoesAsItIsWithCRLFLines() {
        let text = attaching(Data("From: dana@example.com\nSubject: Plan\n\nShip it?\r\n".utf8))
        #expect(text.contains("Content-Type: message/rfc822;\r\n name=\"Plan.eml\"\r\n"))
        #expect(
            text.contains(
                "Content-Transfer-Encoding: 7bit\r\n\r\nFrom: dana@example.com\r\nSubject: Plan\r\n\r\nShip it?\r\n--B-mix--"
            ))
    }

    private func picture(_ name: String, bytes: Int) -> DraftAttachment {
        DraftAttachment(
            filename: "\(name).png", mimeType: "image/png", content: .data(Data(repeating: 0x41, count: bytes)),
            contentID: name)
    }

    /// A reader that matches boundaries by how they start must still tell one multipart's from another's.
    @Test func noBoundaryIsTheStartOfAnother() {
        var draft = draft
        draft.quote = MessageBody(html: "<img src=\"cid:logo\">", plain: "")
        draft.attachments = [DraftAttachment(filename: "a.txt", mimeType: "text/plain", data: Data("a".utf8))]
        draft.inlineImages = [picture("logo", bytes: 1)]
        let boundaries = written(draft).matches(of: /boundary="([^"]+)"/).map { String($0.output.1) }
        #expect(boundaries.count == 3)
        for boundary in boundaries {
            #expect(!boundaries.contains { $0 != boundary && $0.hasPrefix(boundary) })
        }
    }

    /// Outlook takes 3 MB: a reply to a message of screenshots goes without the ones that don't fit, not not at all.
    @Test func quotedPicturesThatWouldPassTheLimitAreLeftOutAndFilesNever() {
        var draft = draft
        draft.quote = MessageBody(html: "<img src=cid:small><img src=cid:big><img src=cid:tiny>", plain: "")
        draft.attachments = [
            DraftAttachment(filename: "a.bin", mimeType: "application/zip", data: Data(repeating: 1, count: 3000))
        ]
        draft.inlineImages = [
            picture("small", bytes: 2000), picture("big", bytes: 50_000), picture("tiny", bytes: 500),
        ]
        let write = { (limit: Int) in
            MIMEWriter.message(
                for: draft, from: Contact(name: nil, address: "me@example.com"), date: Date(timeIntervalSince1970: 0),
                in: .gmt, messageID: "id1@goodmail.app", atMost: limit, boundary: "B")
        }
        let fitted = write(20_000)
        #expect(fitted.count <= 20_000)
        #expect(
            read(String(decoding: fitted, as: UTF8.self)).attachments.map(\.filename) == [
                "small.png", "tiny.png", "a.bin",
            ])
        #expect(read(String(decoding: write(100_000), as: UTF8.self)).attachments.count == 4)
        #expect(
            read(String(decoding: write(100), as: UTF8.self)).attachments.map(\.filename) == ["a.bin"],
            "too big even without pictures: it goes whole, for the provider to refuse")
    }

    /// A server may refuse a line over 998 characters, and names and IDs come from mail other people wrote.
    @Test func noLineIsLongHoweverLongANameIs() throws {
        var draft = draft
        let long = String(repeating: "a", count: 1100)
        let name = Array(repeating: "Very Long Name", count: 100).joined(separator: " ")
        draft.to = [Contact(name: name, address: "d@example.com")]
        draft.inReplyTo = "\(long)@example.com"
        draft.references = ["m1@example.com", "\(long)@example.com"]
        draft.attachments = [DraftAttachment(filename: "\(long).txt", mimeType: "text/plain", data: Data("a".utf8))]
        let text = written(draft)
        #expect(text.components(separatedBy: "\r\n").allSatisfy { $0.count <= 78 })
        #expect(!text.contains("In-Reply-To:"), "an ID too long for any line can't be written")
        #expect(text.contains("References: <m1@example.com>\r\n"))
        let message = read(text)
        #expect(message.to == draft.to)
        #expect(message.attachments.map(\.filename) == ["\(long).txt"])
    }

    @Test func twoSpacesInARowNeverLeaveALineOfWhiteSpaceAlone() {
        var draft = draft
        draft.subject = String(repeating: "a", count: 67) + "  " + String(repeating: "b", count: 80)
        let text = written(draft)
        #expect(headerLines(text).allSatisfy { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        // Unfolded as the standard says, by taking out each line break alone.
        #expect(text.replacing("\r\n ", with: " ").contains("Subject: \(draft.subject)\r\n"))
    }

    @Test func textThatSpellsAnEncodedWordReadsBackAsItWasTyped() {
        var draft = draft
        draft.subject = "=?UTF-8?B?8J+YgA==?= literal"
        draft.to = [Contact(name: "=?UTF-8?Q?x?=", address: "d@example.com")]
        draft.attachments = [DraftAttachment(filename: "=?UTF-8?Q?x?=.txt", mimeType: "text/plain", data: Data())]
        let message = read(written(draft))
        #expect(message.subject == draft.subject)
        #expect(message.to == draft.to)
        #expect(message.attachments.map(\.filename) == ["=?UTF-8?Q?x?=.txt"])
    }

    @Test func anAddressCannotBringAnotherRecipientAlong() {
        var draft = draft
        draft.to = [Contact(name: "Dana", address: "dana@example.com>, <thief@example.com")]
        draft.bcc = []
        let text = written(draft)
        #expect(read(text).to.count == 1)
        #expect(!text.contains("<thief@example.com"))
    }

    /// A line an encoded line wraps onto is as much a line to a mail store as the first.
    @Test func noEncodedLineStartsWithFromAfterASoftBreak() {
        let line = String(repeating: "x", count: 75) + "From here"
        let lines = QuotedPrintable.lines(of: Array(line.utf8))
        #expect(lines == [String(repeating: "x", count: 75) + "=", "=46rom here"])
    }

    /// A copy an older version wrote, or one a service wrote out again in its own words, carries no file IDs.
    @Test func aCopyWithoutFileIDsStillGivesEachFile() {
        var draft = draft
        draft.quote = MessageBody(html: "<img src=\"cid:Logo\">", plain: "")
        draft.attachments = [
            DraftAttachment(filename: "a.txt", mimeType: "text/plain", data: Data("first".utf8)),
            DraftAttachment(filename: "a.txt", mimeType: "text/plain", data: Data("second".utf8)),
            DraftAttachment(filename: "gone.txt", mimeType: "text/plain", content: .data(Data("x".utf8))),
        ]
        draft.inlineImages = [picture("Logo", bytes: 3)]
        var saved = draft
        saved.attachments.removeLast()
        let copy = written(saved).replacing(/X-Attachment-Id: [^\r]+\r\n/, with: "").replacing("<Logo>", with: "<logo>")
        #expect(
            MIMEPart(parsing: Data(copy.utf8)).bytes(ofWritten: draft.attachments + draft.inlineImages) == [
                draft.attachments[0].id: Data("first".utf8), draft.attachments[1].id: Data("second".utf8),
                draft.inlineImages[0].id: Data("AAA".utf8),
            ])
    }

    @Test func eachFileIsMarkedWithTheDraftsFileItWasWrittenFrom() {
        var draft = draft
        draft.quote = MessageBody(html: "<img src=\"cid:logo\">", plain: "")
        draft.attachments = [DraftAttachment(filename: "a.txt", mimeType: "text/plain", data: Data("a".utf8))]
        draft.inlineImages = [
            DraftAttachment(
                filename: "logo.png", mimeType: "image/png", content: .data(Data("b".utf8)), contentID: "logo")
        ]
        #expect(
            MIMEPart(parsing: Data(written(draft).utf8)).bytes(ofWritten: draft.attachments + draft.inlineImages)
                == [draft.attachments[0].id: Data("a".utf8), draft.inlineImages[0].id: Data("b".utf8)])
    }

    @Test(arguments: [
        Data("Subject: סיכום\r\n\r\nשלום".utf8), Data(("Subject: x\r\n\r\n" + String(repeating: "a", count: 999)).utf8),
    ])
    func aMessageThatIsNot7BitGoesAsBase64(_ raw: Data) throws {
        let text = attaching(raw)
        #expect(text.contains("Content-Type: message/rfc822"))
        #expect(text.contains("Content-Transfer-Encoding: base64\r\n\r\n\(raw.base64EncodedString().prefix(76))"))
    }
}
