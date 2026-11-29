import Foundation
import Testing

@testable import MailCore

/// What a message's parts add up to: one body, in both forms, and the files a reader lists.
struct MIMEContentTests {
    private func text(_ type: String, _ words: String, id: String = "t", headers: [(String, String)] = []) -> MIMEPart {
        MIMEPart(partID: id, mimeType: type, headers: headers, data: Data(words.utf8))
    }

    private func multipart(_ kind: String, _ parts: [MIMEPart], headers: [(String, String)] = []) -> MIMEPart {
        MIMEPart(partID: "", mimeType: "multipart/\(kind)", headers: headers, parts: parts)
    }

    private func file(
        _ type: String, name: String = "", id: String = "f", contentID: String? = nil, disposition: String? = nil
    ) -> MIMEPart {
        var headers: [(String, String)] = []
        if let contentID { headers.append(("Content-ID", "<\(contentID)>")) }
        if let disposition { headers.append(("Content-Disposition", disposition)) }
        return MIMEPart(partID: id, mimeType: type, headers: headers, filename: name, size: 10, fetchToken: "token")
    }

    @Test func anAlternativeReplacesNothingBeforeIt() {
        let content = multipart(
            "mixed",
            [
                text("text/plain", "Intro"),
                multipart("alternative", [text("text/plain", "Hello"), text("text/html", "<p>Hello</p>")]),
            ]
        ).content()
        #expect(content.body.plain == "Intro\n\nHello")
        #expect(
            content.body.html
                == #"<div style="white-space: pre-wrap"><div dir="auto">Intro</div></div><br><p>Hello</p>"#)
    }

    @Test func aListsFooterAfterTheBodyShowsInBothForms() {
        let content = multipart(
            "mixed",
            [
                multipart("alternative", [text("text/plain", "Hello"), text("text/html", "<p>Hello</p>")]),
                text("text/plain", "Unsubscribe: list@x.com"),
            ]
        ).content()
        #expect(content.body.plain == "Hello\n\nUnsubscribe: list@x.com")
        #expect(content.body.html?.hasPrefix("<p>Hello</p><br>") == true)
        #expect(content.body.html?.contains("Unsubscribe: list@x.com") == true)
    }

    @Test func htmlOnlyStretchesGiveThePlainFormTheirWords() {
        let content = multipart("mixed", [text("text/plain", "One"), text("text/html", "<p>Two &amp; three</p>")])
            .content()
        #expect(content.body.plain == "One\n\nTwo & three")
    }

    @Test func formsThisAppDoesNotReadAreNotFiles() {
        let content = multipart(
            "alternative",
            [
                text("text/plain", "Hello"), text("text/x-amp-html", "<html amp4email></html>"),
                text("text/watch-html", "<b>Hello</b>"), text("text/html", "<p>Hello</p>"),
                text("text/calendar", "BEGIN:VCALENDAR", id: "5"),
            ]
        ).content()
        #expect(content.body == MessageBody(html: "<p>Hello</p>", plain: "Hello"))
        #expect(content.attachments.map(\.filename) == ["Invitation.ics"])
    }

    /// Apple Mail writes the HTML form as a mixed part, its files between stretches of HTML.
    @Test func anAlternativesRichFormCarriesItsFiles() {
        let content = multipart(
            "alternative",
            [
                text("text/plain", "Above\n\nBelow"),
                multipart(
                    "mixed",
                    [
                        text("text/html", "<p>Above</p>"), file("application/pdf", name: "a.pdf"),
                        text("text/html", "<p>Below</p>"),
                    ]
                ),
            ]
        ).content()
        #expect(content.body == MessageBody(html: "<p>Above</p><br><p>Below</p>", plain: "Above\n\nBelow"))
        #expect(content.attachments.map(\.filename) == ["a.pdf"])
    }

    @Test func aPictureIsInlineOnlyWhereTheBodyShowsIt() {
        let html =
            #"<p><img src="cid:Logo%40x"></p><div style="background:url('cid:bg@x')"><a href="cid:doc@x">PDF</a></div>"#
        let content = multipart(
            "related",
            [
                text("text/html", html),
                file("image/png", name: "logo.png", id: "2", contentID: "logo@x", disposition: "attachment"),
                file("image/png", name: "bg.png", id: "3", contentID: "bg@x", disposition: "inline"),
                file("image/png", name: "photo.png", id: "4", contentID: "photo@x", disposition: "inline"),
                file("application/pdf", name: "doc.pdf", id: "5", contentID: "doc@x", disposition: "inline"),
            ]
        ).content()
        #expect(content.attachments.map(\.isInline) == [true, true, false, false])
    }

    @Test func aRelatedsRootIsTheBodyAndWhatItNamesAreItsFiles() {
        let content = multipart(
            "related",
            [
                file("image/png", name: "a.png", id: "1", contentID: "a@x"),
                text("text/html", "<img src='cid:a@x'>", id: "2", headers: [("Content-ID", "<root@x>")]),
                text("text/html", "<p>framed</p>", id: "3", headers: [("Content-ID", "<frame@x>")]),
            ], headers: [("Content-Type", #"multipart/related; start="<root@x>"; boundary=b"#)]
        ).content()
        #expect(content.body.html == "<img src='cid:a@x'>")
        #expect(content.attachments.map(\.id) == ["1", "3"])
        #expect(content.attachments.first?.isInline == true)
    }

    /// Some senders use related where they mean alternative: the message is said once, in two forms.
    @Test func aRelatedThatHoldsAPlainAndAnHTMLFormIsOneBody() {
        let content = multipart(
            "related",
            [
                text("text/plain", "Hello", id: "1"), text("text/html", "<p>Hello</p><img src=cid:a@x>", id: "2"),
                file("image/png", name: "a.png", id: "3", contentID: "a@x"),
            ]
        ).content()
        #expect(content.body == MessageBody(html: "<p>Hello</p><img src=cid:a@x>", plain: "Hello"))
        #expect(content.attachments.map(\.isInline) == [true])
    }

    @Test func aPictureTheBodyShowsIsInlineWhateverItsTypeIsCalled() {
        let content = multipart(
            "related",
            [
                text("text/html", "<img src=\"cid:Photo@X\">"),
                file("application/octet-stream", name: "photo.jpg", id: "2", contentID: "photo@x"),
            ]
        ).content()
        #expect(content.attachments.map(\.isInline) == [true])
    }

    /// The plain form of an alternative can be the only one that carries a file.
    @Test func aFileOnlyTheUnshownFormCarriesIsStillListed() {
        let report = file("application/pdf", name: "report.pdf", id: "1.2")
        let content = multipart(
            "alternative",
            [
                multipart("mixed", [text("text/plain", "Hello"), report]),
                multipart(
                    "mixed",
                    [
                        text("text/html", "<p>Hello</p>"), file("application/pdf", name: "report.pdf", id: "2.2"),
                        file("text/csv", name: "data.csv", id: "2.3"),
                    ]),
            ]
        ).content()
        #expect(content.body == MessageBody(html: "<p>Hello</p>", plain: "Hello"))
        #expect(content.attachments.map(\.id) == ["2.2", "2.3"], "the same file in both forms is listed once")

        let plainOnly = multipart(
            "alternative",
            [multipart("mixed", [text("text/plain", "Hello"), report]), text("text/html", "<p>Hello</p>")]
        ).content()
        #expect(plainOnly.attachments.map(\.id) == ["1.2"])
    }

    @Test func aBodyReadWithoutItsWordsLeavesItsFilesAsTheyWereMarked() {
        let files = [
            Attachment(id: "1", filename: "a.png", mimeType: "image/png", size: 1, contentID: "a@x", isInline: true)
        ]
        #expect(InlineImages.listingUnshown(files, of: MessageBody()) == files, "nothing says the body hides it")
        #expect(InlineImages.listingUnshown(files, of: MessageBody(html: "<p>no picture</p>"))[0].isInline == false)
    }

    @Test func aSignatureOverTheMessageIsNotAFile() {
        let content = multipart(
            "signed", [text("text/plain", "Signed"), file("application/pkcs7-signature", name: "smime.p7s")]
        ).content()
        #expect(content.body.plain == "Signed")
        #expect(content.attachments.isEmpty)
    }

    @Test func partsWithoutANameAreNamedForWhatTheyAre() {
        let forwarded = MIMEPart(
            partID: "2", mimeType: "message/rfc822", data: Data("Subject: Q3: plan\r\n\r\nHi".utf8))
        let content = multipart(
            "mixed", [text("text/plain", "See attached"), forwarded, file("image/png"), file("application/x-unknown")]
        ).content()
        #expect(content.attachments.map(\.filename) == ["Q3 plan.eml", "Image.png", "Attachment"])
    }

    @Test func flowedTextIsPutBackIntoParagraphs() {
        let flowed = text(
            "text/plain",
            ">> Quoted text that \r\n>> goes on. \r\n> Another \r\n> depth.\r\nA paragraph \r\nthat flows, \r\n\r\n From stuffed\r\n-- \r\nDana",
            headers: [("Content-Type", "text/plain; charset=utf-8; format=flowed")])
        #expect(
            flowed.content().body.plain
                == ">> Quoted text that goes on. \n> Another depth.\nA paragraph that flows, \n\nFrom stuffed\n-- \nDana"
        )
    }

    @Test func flowedTextWithoutSpacesBetweenWordsDropsTheMark() {
        #expect(FlowedText.unflowed("日本 \n語", deletingSpaces: true) == "日本語")
        #expect(FlowedText.unflowed("fixed line\nnext", deletingSpaces: true) == "fixed line\nnext")
    }

    @Test func aReplyWithoutReferencesThreadsOnWhatItAnswers() {
        #expect(Message.references(references: "", inReplyTo: "<a@x>") == ["a@x"])
        #expect(Message.references(references: "<r@x> <a@x>", inReplyTo: "<a@x>") == ["r@x", "a@x"])
    }

    @Test func aMessageCachedWithEveryContentIDInlineListsWhatItsBodyDoesNotShow() throws {
        let cached = Message(
            id: Message.ID(accountID: AccountID(rawValue: "a"), messageID: "m"), threadID: "t",
            from: Contact(name: nil, address: "a@x.com"), subject: "", date: Date(timeIntervalSince1970: 0),
            body: MessageBody(html: #"<img src="cid:shown@x">"#),
            attachments: [
                Attachment(
                    id: "1", filename: "a.png", mimeType: "image/png", size: 1, contentID: "shown@x", isInline: true),
                Attachment(
                    id: "2", filename: "b.pdf", mimeType: "application/pdf", size: 1, contentID: "b@x", isInline: true),
            ])
        let decoded = try JSONDecoder().decode(Message.self, from: JSONEncoder().encode(cached))
        #expect(decoded.attachments.map(\.isInline) == [true, false])
    }
}
