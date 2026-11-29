import Foundation
import MailCore
import Testing

@testable import MailCore

struct DraftTests {
    private let account = AccountID(rawValue: "a")
    private let me = "me@example.com"
    private let utc = TimeZone(identifier: "UTC")!

    private func message(
        from: Contact, to: [Contact], cc: [Contact] = [], replyTo: [Contact] = [], subject: String = "Plan"
    ) -> Message {
        Message(
            id: Message.ID(accountID: account, messageID: "m2"), threadID: "t1", from: from, to: to, cc: cc,
            replyTo: replyTo, subject: subject, date: Date(timeIntervalSince1970: 1_791_800_000),
            body: MessageBody(html: "<html><body><p>Ship it?</p></body></html>", plain: "Ship it?\n\nDana"),
            internetMessageID: "m2@example.com", references: ["m1@example.com"])
    }

    private let dana = Contact(name: "Dana Levi", address: "dana@example.com")
    private let avi = Contact(name: "Avi", address: "avi@example.com")

    @Test func replyGoesToTheSenderAndThreads() {
        let draft = Draft.reply(
            to: message(from: dana, to: [Contact(name: nil, address: me), avi]), all: false, accountEmail: me,
            timeZone: utc)
        #expect(draft.to == [dana])
        #expect(draft.cc.isEmpty)
        #expect(draft.subject == "Re: Plan")
        #expect(draft.threadID == "t1")
        #expect(draft.inReplyTo == "m2@example.com")
        #expect(draft.references == ["m1@example.com", "m2@example.com"])
    }

    @Test func replyAllKeepsEveryoneButMe() {
        let draft = Draft.reply(
            to: message(from: dana, to: [Contact(name: "Me", address: "ME@example.com"), avi], cc: [dana]),
            all: true, accountEmail: me, timeZone: utc)
        #expect(draft.to == [dana])
        #expect(draft.cc == [avi], "the sender isn't repeated in Cc, and I'm left out")
    }

    @Test func replyHonorsReplyToAndMyOwnMessages() {
        let list = Contact(name: nil, address: "list@example.com")
        #expect(
            Draft.reply(to: message(from: dana, to: [avi], replyTo: [list]), all: false, accountEmail: me).to == [list])
        let mine = message(from: Contact(name: nil, address: me), to: [avi])
        #expect(Draft.reply(to: mine, all: false, accountEmail: me).to == [avi], "a reply to myself goes to them")
    }

    @Test func forwardsListTheFilesAndCarryThePicturesTheBodyShows() {
        var original = message(from: dana, to: [avi])
        original.attachments = [
            Attachment(id: "2", filename: "plan.pdf", mimeType: "application/pdf", size: 900, fetchToken: "a"),
            Attachment(
                id: "3", filename: "logo.png", mimeType: "image/png", size: 40, contentID: "logo", isInline: true,
                fetchToken: "b"),
        ]
        let draft = Draft.forward(original)
        #expect(draft.attachments.map(\.filename) == ["plan.pdf"])
        #expect(draft.attachments.first?.content == .forwarded(original.attachments[0], in: original.id))
        #expect(draft.attachments.first?.size == 900)
        let logo = [DraftAttachment.Content.forwarded(original.attachments[1], in: original.id)]
        #expect(draft.inlineImages.map(\.content) == logo)
        #expect(draft.inlineImages.map(\.contentID) == ["logo"])
        let reply = Draft.reply(to: original, all: false, accountEmail: me)
        #expect(reply.attachments.isEmpty)
        #expect(reply.inlineImages.map(\.content) == logo, "the quote shows the picture too")
    }

    @Test func forwardingAsAttachmentCarriesTheWholeOriginalInItsThread() {
        var original = message(from: dana, to: [avi])
        original.attachments = [
            Attachment(id: "2", filename: "plan.pdf", mimeType: "application/pdf", size: 900, fetchToken: "a")
        ]
        let draft = Draft.forwardAsAttachment(original)
        #expect(draft.to.isEmpty)
        #expect(draft.subject == "Fwd: Plan")
        #expect(draft.quote == nil, "the original travels as a file, not a quote")
        #expect(draft.threadID == "t1")
        #expect(draft.references == ["m1@example.com", "m2@example.com"])
        let file = draft.attachments.first
        #expect(draft.attachments.count == 1)
        #expect(file?.filename == "Plan.eml")
        #expect(file?.mimeType == "message/rfc822")
        #expect(file?.content == .message(original.id, size: 41 + 14 + 1200), "the body and the file, as base64")
    }

    @Test(arguments: [
        ("Q3: plan / budget?", "Q3 plan  budget.eml"), ("  ", "Untitled.eml"), ("תוכנית", "תוכנית.eml"),
        ("👨‍👩‍👧‍👦 trip", "👨‍👩‍👧‍👦 trip.eml"), ("a\u{0}b\u{2028}c\r\nd", "abcd.eml"),
    ])
    func aForwardedMessageIsNamedForItsSubject(subject: String, name: String) {
        let wording = QuoteWording(
            locale: Locale(identifier: "en_US"), attribution: { _, _ in "" }, forwardedMessage: "", from: "",
            date: "", subject: "", to: "", cc: "", untitledMessage: "Untitled")
        let draft = Draft.forwardAsAttachment(message(from: dana, to: [], subject: subject), wording: wording)
        #expect(draft.attachments.first?.filename == name)
    }

    @Test func editingAsNewCopiesTheMessageOutsideItsThread() {
        let boss = Contact(name: "Boss", address: "boss@example.com")
        var sent = message(from: Contact(name: nil, address: me), to: [dana], cc: [avi])
        sent.bcc = [boss]
        sent.attachments = [
            Attachment(id: "2", filename: "plan.pdf", mimeType: "application/pdf", size: 900, fetchToken: "a")
        ]
        let draft = Draft.editAsNew(sent)
        #expect(draft.to == [dana])
        #expect(draft.cc == [avi])
        #expect(draft.bcc == [boss])
        #expect(draft.subject == "Plan", "no Re: or Fwd:")
        #expect(draft.body == MessageBody(html: "<p>Ship it?</p>", plain: "Ship it?"))
        #expect(draft.attachments.map(\.content) == [.forwarded(sent.attachments[0], in: sent.id)])
        #expect(draft.threadID == nil)
        #expect(draft.inReplyTo == nil)
        #expect(draft.references.isEmpty)
        #expect(draft.savedDraft == nil, "sending it leaves the original alone")
        #expect(draft.quote == nil)
    }

    @Test func attachmentsQueuedWithTheirBytesStillDecode() throws {
        let json =
            #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","filename":"a.txt","mimeType":"text/plain","data":"aGk="}"#
        let decoded = try JSONDecoder().decode(DraftAttachment.self, from: Data(json.utf8))
        #expect(decoded.data == Data("hi".utf8))
        let forwarded = DraftAttachment(
            filename: "b", mimeType: "text/plain",
            content: .forwarded(
                Attachment(id: "1", filename: "b", mimeType: "text/plain", size: 1),
                in: Message.ID(
                    accountID: account, messageID: "m")))
        #expect(try JSONDecoder().decode(DraftAttachment.self, from: JSONEncoder().encode(forwarded)) == forwarded)
        let whole = DraftAttachment(
            filename: "Plan.eml", mimeType: "message/rfc822",
            content: .message(Message.ID(accountID: account, messageID: "m"), size: 10))
        #expect(try JSONDecoder().decode(DraftAttachment.self, from: JSONEncoder().encode(whole)) == whole)
    }

    @Test func subjectsArentPrefixedTwice() {
        #expect(
            Draft.reply(to: message(from: dana, to: [], subject: "RE: Plan"), all: false, accountEmail: me)
                .subject == "RE: Plan")
        #expect(Draft.forward(message(from: dana, to: [], subject: "Fw: Plan")).subject == "Fw: Plan")
        #expect(Draft.forward(message(from: dana, to: [])).subject == "Fwd: Plan")
    }

    @Test func theQuoteCarriesTheOriginalAndItsAttribution() throws {
        let draft = Draft.reply(
            to: message(from: dana, to: []), all: false, accountEmail: me, timeZone: utc)
        let quote = try #require(draft.quote)
        #expect(quote.html?.contains("Dana Levi &lt;dana@example.com&gt; wrote:") == true)
        #expect(quote.html?.contains("<blockquote class=\"gmail_quote\" type=\"cite\"") == true)
        #expect(quote.html?.contains("<p>Ship it?</p></blockquote>") == true, "the original's body, not its document")
        #expect(quote.plain?.hasSuffix("> Ship it?\n>\n> Dana") == true)
    }

    /// Mail as it comes off the wire ends its lines with CRLF, which Swift reads as one character, not a "\n".
    @Test func aQuoteOfMailWithCRLFLinesQuotesEveryLine() throws {
        var original = message(from: dana, to: [])
        original.body = MessageBody(plain: "Ship it?\r\n\r\nDana\r\n")
        let quote = try #require(Draft.reply(to: original, all: false, accountEmail: me, timeZone: utc).quote)
        #expect(quote.plain?.hasSuffix("> Ship it?\n>\n> Dana\n>") == true)
        #expect(quote.html?.contains("<div dir=\"auto\">Ship it?</div><br><div dir=\"auto\">Dana</div>") == true)
    }

    @Test func aReplyToAMessageWithNoSubjectIsJustRe() {
        #expect(
            Draft.reply(to: message(from: dana, to: [], subject: ""), all: false, accountEmail: me).subject == "Re:")
    }

    @Test func anHTMLOnlyOriginalIsQuotedInThePlainTextToo() throws {
        var original = message(from: dana, to: [avi])
        original.body = MessageBody(html: "<div>Ship it?</div><div>Dana</div>")
        let reply = try #require(Draft.reply(to: original, all: false, accountEmail: me, timeZone: utc).quote)
        #expect(reply.plain?.hasSuffix("wrote:\n> Ship it?\n> Dana") == true)
        let forward = try #require(Draft.forward(original, timeZone: utc).quote)
        #expect(forward.plain?.hasSuffix("\n\nShip it?\nDana") == true)
    }

    @Test func aQuoteKeepsTheDirectionAndLookOfTheOriginalsPage() throws {
        var original = message(from: dana, to: [])
        original.body = MessageBody(
            html: """
                <html dir="rtl"><head><style>p { margin: 0 }</style></head>\
                <body bgcolor="#f4f4f4" style="font-family: 'Arial'"><p>שלום</p></body></html>
                """)
        let block = "<div dir=\"rtl\" style=\"background-color:#f4f4f4;font-family: 'Arial'\"><p>שלום</p></div>"
        let reply = try #require(Draft.reply(to: original, all: false, accountEmail: me, timeZone: utc).quote?.html)
        #expect(reply.contains("padding-left:1ex\">\(block)</blockquote>"), "without its style sheets")
        let forward = try #require(Draft.forward(original, timeZone: utc).quote?.html)
        #expect(forward.contains("<style>p { margin: 0 }</style>\(block)</div>"), "a forward keeps them")
    }

    /// A draft saved with its quote comes back as one page; the quote must not be read into the editor.
    @Test(arguments: [
        (
            "<!doctype html><html><head><meta charset=\"utf-8\"><style>p{margin:0}</style></head><body>"
                + "<div dir=\"ltr\">Thanks!</div><br><div class=\"gmail_quote\"><p>old</p></div></body></html>",
            "<div dir=\"ltr\">Thanks!</div>", "<style>p{margin:0}</style><div class=\"gmail_quote\"><p>old</p></div>",
            "old"
        ),
        (
            "<div dir=\"ltr\">Thanks!</div><br><div class=\"gmail_quote gmail_quote_container\">old</div>",
            "<div dir=\"ltr\">Thanks!</div>", "<div class=\"gmail_quote gmail_quote_container\">old</div>", "old"
        ),
        (
            "<html><body>Thanks!<br><div><br><blockquote type=\"cite\">old</blockquote></div></body></html>",
            "Thanks!<br><div>", "<blockquote type=\"cite\">old</blockquote></div>", "> old"
        ),
        (
            "<body><div>Thanks!</div><div id=\"appendonsend\"></div><hr><div id=\"divRplyFwdMsg\">old</div></body>",
            "<div>Thanks!</div>", "<div id=\"appendonsend\"></div><hr><div id=\"divRplyFwdMsg\">old</div>", "old"
        ),
        (
            "<div>Thanks!</div><div class=\"moz-cite-prefix\">On Monday, Dana wrote:<br></div>"
                + "<blockquote type=\"cite\"><div>old</div><blockquote type=\"cite\">older</blockquote></blockquote>",
            "<div>Thanks!</div>",
            "<div class=\"moz-cite-prefix\">On Monday, Dana wrote:<br></div>"
                + "<blockquote type=\"cite\"><div>old</div><blockquote type=\"cite\">older</blockquote></blockquote>",
            "On Monday, Dana wrote:\n> old\n> > older"
        ),
    ])
    func reopeningASavedReplyKeepsItsQuoteApartFromWhatWasWritten(
        html: String, written: String, quote: String, quotePlain: String
    ) {
        var saved = message(from: Contact(name: nil, address: me), to: [dana])
        saved.body = MessageBody(html: html, plain: "Thanks!\n\n> old")
        let draft = Draft.editing(saved)
        #expect(draft.body == MessageBody(html: written, plain: "Thanks!"))
        #expect(draft.quote == MessageBody(html: quote, plain: quotePlain), "quoted lines keep their > in plain text")
    }

    @Test func aQuoteTheWriterMadeThemselvesStaysInWhatTheyWrote() {
        var saved = message(from: Contact(name: nil, address: me), to: [dana])
        let html = "<div dir=\"ltr\">See:</div><blockquote dir=\"ltr\" style=\"margin:0\"><div>this</div></blockquote>"
        saved.body = MessageBody(html: html, plain: "See:\nthis")
        let draft = Draft.editing(saved)
        #expect(draft.body.html == html)
        #expect(draft.quote == nil)
    }

    @Test func reopeningAPlainTextDraftKeepsItAsItIs() {
        var saved = message(from: Contact(name: nil, address: me), to: [dana])
        saved.body = MessageBody(plain: "Thanks!\n\n> old")
        #expect(Draft.editing(saved).body == saved.body)
    }

    @Test func reopeningASavedDraftRestoresItsRecipients() {
        let boss = Contact(name: "Boss", address: "boss@example.com")
        var saved = message(from: Contact(name: nil, address: me), to: [dana], cc: [avi])
        saved.bcc = [boss]
        let draft = Draft.editing(saved)
        #expect(draft.to == [dana])
        #expect(draft.cc == [avi])
        #expect(draft.bcc == [boss])
        #expect(draft.savedDraft == saved.id)
    }

    @Test func messagesCachedWithoutABccStillDecode() throws {
        let saved = message(from: dana, to: [avi])
        var json = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        #expect(json.removeValue(forKey: "bcc") != nil)
        let decoded = try JSONDecoder().decode(Message.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded == saved)
        #expect(decoded.bcc.isEmpty)
    }

    @Test func forwardsKeepTheThreadAndListTheOriginalHeaders() throws {
        let draft = Draft.forward(message(from: dana, to: [avi]), timeZone: utc)
        #expect(draft.to.isEmpty)
        #expect(draft.threadID == "t1")
        #expect(draft.inReplyTo == nil)
        let plain = try #require(draft.quote?.plain)
        #expect(plain.contains("From: Dana Levi <dana@example.com>"))
        #expect(plain.contains("To: Avi <avi@example.com>"))
    }

    /// The words a Hebrew reader's app would pass, as its String Catalog has them.
    private let hebrew = QuoteWording(
        locale: Locale(identifier: "he_IL"), attribution: { "בתאריך \($0), מאת \($1):" },
        forwardedMessage: "---------- הודעה שהועברה ---------", from: "מאת:", date: "תאריך:", subject: "נושא:",
        to: "אל:", cc: "עותק:", untitledMessage: "הודעה")

    @Test func aHebrewReplyQuotesInHebrewRightToLeftWithTheAddressKeptWhole() throws {
        let draft = Draft.reply(
            to: message(from: dana, to: []), all: false, accountEmail: me, wording: hebrew, timeZone: utc)
        let quote = try #require(draft.quote)
        #expect(
            quote.plain?.hasPrefix(
                "בתאריך \u{2068}12 באוק׳ 2026, 10:13\u{2069}, מאת \u{2068}Dana Levi <dana@example.com>\u{2069}:\n")
                == true)
        #expect(quote.html?.contains("<div dir=\"rtl\" class=\"gmail_attr\">בתאריך") == true)
    }

    @Test func aHebrewForwardNamesItsFieldsInHebrew() throws {
        let draft = Draft.forward(message(from: dana, to: [avi]), wording: hebrew, timeZone: utc)
        let plain = try #require(draft.quote?.plain)
        #expect(
            plain.hasPrefix("---------- הודעה שהועברה ---------\nמאת: \u{2068}Dana Levi <dana@example.com>\u{2069}\n"))
        #expect(plain.contains("נושא: \u{2068}Plan\u{2069}"))
        #expect(draft.subject == "Fwd: Plan", "the subject prefix is the standard one in every language")
    }

    @Test func englishNeedsNoIsolation() throws {
        let plain = try #require(Draft.forward(message(from: dana, to: [avi]), timeZone: utc).quote?.plain)
        #expect(!plain.contains("\u{2068}"))
        #expect(plain.contains("Date: Oct 12, 2026"))
    }
}
