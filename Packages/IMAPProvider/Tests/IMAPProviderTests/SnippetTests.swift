import Foundation
import MailCore
import Testing

@testable import IMAPProvider

/// Snippets from the start of a message's text, which can be all style sheet, as Apple's TestFlight mail is.
struct SnippetTests {
    static let html =
        #"<html><head><title>Ready</title><style type="text/css">"#
        + String(repeating: "A { text-decoration: none; } A:link { color: #0088CC; } ", count: 60)
        + "</style></head><body><p>Goodmail 1.0 (18) for iOS is now available to test.</p></body></html>"
    /// The first bytes of `html`, as many as a header fetch asks for.
    static let cut = String(decoding: html.utf8.prefix(IMAPCommand.snippetBytes), as: UTF8.self)
    static let htmlFields = "Content-Type: text/html; charset=utf-8\r\n\r\n"
    /// One run of a marketing mail's preheader filler (U+034F, U+200C, a no-break space) in quoted-printable UTF-8.
    static let filler = "=CD=8F =E2=80=8C=C2=A0"

    /// One message's line of a header FETCH, with an HTML body's start.
    static func fetchLine(
        uid: UInt32, text: String, fields: String = htmlFields
    ) -> String {
        return
            #"S: * 1 FETCH (UID \#(uid) FLAGS () INTERNALDATE "16-Nov-2026 09:43:00 +0000" ENVELOPE (NIL "Ready" NIL NIL NIL NIL NIL NIL NIL "<m\#(uid)@apple.com>") "#
            + "BODY[HEADER.FIELDS (CONTENT-TYPE)] {\(fields.utf8.count)}\\r\\n\(fields.replacing("\r\n", with: "\\r\\n")) "
            + "BODY[TEXT]<0> {\(text.utf8.count)}\\r\\n\(text))"
    }

    static func header(
        uid: UInt32, text: String, fields: String = htmlFields,
        fetchedTextBytes: Int
    ) throws -> IMAPMessageHeader {
        let line =
            fetchLine(uid: uid, text: text, fields: fields).dropFirst(3).replacing("\\r\\n", with: "\r\n") + "\r\n"
        guard case .data(let values) = try IMAPParser.response(from: Data(line.utf8)) else {
            throw ScriptedTransport.Unexpected(description: "not data: \(line)")
        }
        return try #require(
            IMAPFetch(response: values).flatMap { IMAPMessageHeader(fetch: $0, fetchedTextBytes: fetchedTextBytes) })
    }

    @Test func textCutShortInsideTheStylesHasNoWordsYet() throws {
        #expect(Self.html.utf8.count > IMAPCommand.snippetBytes)
        let header = try Self.header(uid: 40, text: Self.cut, fetchedTextBytes: IMAPCommand.snippetBytes)
        #expect(header.snippet == .pastFetchedBytes)
    }

    @Test func wholeTextWithoutWordsHasAnEmptySnippet() throws {
        let header = try Self.header(uid: 40, text: "<p></p>", fetchedTextBytes: IMAPCommand.snippetBytes)
        #expect(header.snippet == .found(""))
    }

    @Test func textPastItsStylesGivesTheFirstWords() throws {
        let header = try Self.header(uid: 40, text: Self.html, fetchedTextBytes: IMAPCommand.longSnippetBytes)
        #expect(header.snippet == .found("Goodmail 1.0 (18) for iOS is now available to test."))
    }

    /// Preheader filler as Flighty sends it, cut wherever the fetched bytes end: never read as Latin-1, never shown.
    @Test(arguments: 0..<filler.utf8.count)
    func preheaderFillerCutAnywhereLeavesTheWords(shortBy: Int) throws {
        let fields = "Content-Type: multipart/alternative; boundary=\"b\"\r\n\r\n"
        let part =
            "--b\r\nContent-Type: text/html; charset=utf-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n"
            + "<div>Our only sale of the year! " + String(repeating: Self.filler, count: 200)
        let cut = String(part.prefix(IMAPCommand.snippetBytes - shortBy))
        let header = try Self.header(
            uid: 40, text: cut, fields: fields, fetchedTextBytes: IMAPCommand.snippetBytes)
        #expect(header.snippet == .found("Our only sale of the year!"))
    }

    static let styleSheet = String(
        repeating: "@media (max-width:720px){table.body{min-width:320px!important}.logo{width:90%!important}}",
        count: 30)
    /// An alternative whose plain part is its HTML with only the tags taken out, as App Store Connect sends:
    /// the title, a number from Outlook's settings and the whole style sheet are left in as text.
    static let tagStrippedAlternative =
        "--b\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n"
        + "<html lang=\"en\">\r\n    Pending Verification Email\r\n    96\r\n    \(styleSheet)\r\n"
        + "    Hello Dana,\r\n    Thank you for your trader contact information.\r\n"
        + "--b\r\nContent-Type: text/html; charset=utf-8\r\n\r\n"
        + "<html><head><title>Pending Verification Email</title><!--[if gte mso 9]><xml>96</xml><![endif]--></head>"
        + "<body><style>\(styleSheet)</style><p>Hello Dana,</p><p>Thank you for your trader contact information.</p>"
        + "</body></html>\r\n--b--\r\n"
    static let alternativeFields = "Content-Type: multipart/alternative; boundary=\"b\"\r\n\r\n"

    static let tagStrippedCut = String(
        decoding: tagStrippedAlternative.utf8.prefix(IMAPCommand.snippetBytes), as: UTF8.self)

    /// Cut before its HTML part, the plain part's words would be its title and style sheet, so it waits for more.
    @Test func plainPartThatIsMarkupCutBeforeTheHTMLPartHasNoWordsYet() throws {
        let header = try Self.header(
            uid: 40, text: Self.tagStrippedCut, fields: Self.alternativeFields,
            fetchedTextBytes: IMAPCommand.snippetBytes)
        #expect(header.snippet == .pastFetchedBytes)
    }

    @Test func plainPartThatIsMarkupGivesTheHTMLPartsWords() throws {
        let header = try Self.header(
            uid: 40, text: Self.tagStrippedAlternative, fields: Self.alternativeFields,
            fetchedTextBytes: IMAPCommand.longSnippetBytes)
        #expect(header.snippet == .found("Hello Dana, Thank you for your trader contact information."))
    }

    /// Still cut inside the style sheet after the longer fetch, it shows no words rather than CSS.
    @Test func plainPartThatIsMarkupStillInItsStyleSheetHasNoWords() throws {
        let long = Self.tagStrippedAlternative.replacing(
            Self.styleSheet, with: String(repeating: Self.styleSheet, count: 15), maxReplacements: 1)
        let cut = String(decoding: long.utf8.prefix(IMAPCommand.longSnippetBytes), as: UTF8.self)
        let header = try Self.header(
            uid: 40, text: cut, fields: Self.alternativeFields, fetchedTextBytes: IMAPCommand.longSnippetBytes)
        #expect(header.snippet.text == "")
    }

    /// A plain part that is really markup with no alternative to wait for has its words read even when cut short:
    /// alone, or before a file in a mixed message.
    @Test(arguments: [
        (fields: "Content-Type: text/plain; charset=utf-8\r\n\r\n", partHeaders: ""),
        (
            fields: "Content-Type: multipart/mixed; boundary=\"b\"\r\n\r\n",
            partHeaders: "--b\r\nContent-Type: text/plain\r\n\r\n"
        ),
    ])
    func plainPartThatIsMarkupWithoutAlternativesKeepsItsWordsCutShort(fields: String, partHeaders: String) throws {
        let text =
            partHeaders + "<html><body><p>Lunch at noon?</p><p>" + String(repeating: "See you there. ", count: 200)
        let cut = String(decoding: text.utf8.prefix(IMAPCommand.snippetBytes), as: UTF8.self)
        let header = try Self.header(uid: 40, text: cut, fields: fields, fetchedTextBytes: IMAPCommand.snippetBytes)
        #expect(header.snippet.text.hasPrefix("Lunch at noon? See you there."))
    }

    @Test func headersFetchMoreTextForMessagesWhoseStartHoldsNoWords() async throws {
        let transcript =
            """
            S: * OK ready
            C: A1 LOGIN "dana@icloud.com" "abcd-efgh-ijkl-mnop"
            S: A1 OK authenticated
            C: A2 SELECT "INBOX"
            S: * 2 EXISTS
            S: * OK [UIDVALIDITY 7] UIDs valid.
            S: A2 OK [READ-WRITE] SELECT completed
            C: A3 UID FETCH 40:41 \(IMAPCommand.headerItems(textBytes: IMAPCommand.snippetBytes))
            \(Self.fetchLine(uid: 40, text: Self.cut))
            \(Self.fetchLine(uid: 41, text: "<p>Lunch at noon?</p>"))
            S: A3 OK FETCH completed
            C: A4 UID FETCH 40 \(IMAPCommand.headerItems(textBytes: IMAPCommand.longSnippetBytes))
            \(Self.fetchLine(uid: 40, text: Self.html))
            S: A4 OK FETCH completed
            C: A5 UID FETCH 42 \(IMAPCommand.headerItems(textBytes: IMAPCommand.snippetBytes))
            \(Self.fetchLine(uid: 42, text: Self.tagStrippedCut, fields: Self.alternativeFields))
            S: A5 OK FETCH completed
            C: A6 UID FETCH 42 \(IMAPCommand.headerItems(textBytes: IMAPCommand.longSnippetBytes))
            \(Self.fetchLine(uid: 42, text: Self.tagStrippedAlternative, fields: Self.alternativeFields))
            S: A6 OK FETCH completed
            """
        let connection = try await IMAPConnection(
            transport: ScriptedTransport(transcript: transcript), security: .tls)
        try await connection.login(user: "dana@icloud.com", password: "abcd-efgh-ijkl-mnop")
        _ = try await connection.select("INBOX")

        let headers = try await connection.headers(of: [40, 41])

        #expect(headers.map(\.uid) == [40, 41])
        #expect(
            headers.map(\.snippet) == [
                .found("Goodmail 1.0 (18) for iOS is now available to test."), .found("Lunch at noon?"),
            ])
        let tagStripped = try await connection.headers(of: [42])
        #expect(tagStripped.map(\.snippet) == [.found("Hello Dana, Thank you for your trader contact information.")])
    }
}
