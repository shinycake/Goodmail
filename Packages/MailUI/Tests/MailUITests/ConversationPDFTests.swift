import Foundation
import MailCore
import PDFKit
import Testing
import UIKit
import WebKit

@testable import MailUI

/// A conversation laid out for print or sharing comes back as pages that carry its words, in time.
@MainActor
struct ConversationPDFTests {
    private func message(_ number: Int, from name: String, body: String) -> Message {
        Message(
            id: Message.ID(accountID: AccountID(rawValue: "a"), messageID: "m\(number)"), threadID: "t",
            from: Contact(name: name, address: "\(name.lowercased())@example.com"),
            to: [Contact(name: nil, address: "me@example.com")], subject: "Plan",
            date: Date(timeIntervalSince1970: 1_800_000_000 + Double(number) * 60),
            body: MessageBody(html: "<html><body><p>\(body)</p></body></html>"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aTwoMessageConversationPrintsItsWords() async throws {
        let data = try await ConversationPDF.data(
            for: [
                message(1, from: "Dana", body: "Thursday works for me."), message(2, from: "Yael", body: "בטח, נתראה."),
            ],
            subject: "Plan for Thursday", appearance: { _ in .light }, allowsRemoteContent: [],
            attachmentData: { _, _ in Data() })

        let document = try #require(PDFDocument(data: data))
        #expect(document.pageCount == 2, "each short message fills one page, with none left blank")
        let text = try #require(document.string)
        #expect(text.contains("Plan for Thursday"))
        #expect(text.contains("Thursday works for me."))
        #expect(text.contains("נתראה"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aLongMessageRunsOnToMorePages() async throws {
        let paragraphs = (1...120).map { "Line \($0) of the agenda." }.joined(separator: "</p><p>")
        let data = try await ConversationPDF.data(
            for: [message(1, from: "Dana", body: paragraphs)], subject: "Agenda", appearance: { _ in .light },
            allowsRemoteContent: [],
            attachmentData: { _, _ in Data() })

        let document = try #require(PDFDocument(data: data))
        #expect(document.pageCount >= 2)
        let pages = (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" }
        #expect(pages.allSatisfy { !$0.isEmpty }, "no page is left blank")
        #expect(pages.last?.contains("Line 120 of the agenda.") == true, "the end of the message reaches the last page")
    }

    /// A page that sends itself elsewhere once it has loaded, as a refresh does: the paper shows the message, not
    /// where it went. (Whether the refresh is refused is `onceItsDocumentHasLoadedAPrintPageLoadsNothingElse`'s to
    /// say: here it may simply not have got anywhere by the time the page is printed.)
    @Test(.timeLimit(.minutes(1)))
    func aMessageThatSendsItsPageElsewhereStillPrintsItsWords() async throws {
        var redirecting = message(1, from: "Dana", body: "Thursday works for me.")
        redirecting.body = MessageBody(
            html: """
                <html><head><meta http-equiv="refresh" content="0;url=https://example.com/elsewhere"></head>\
                <body><p>Thursday works for me.</p></body></html>
                """)
        let data = try await ConversationPDF.data(
            for: [redirecting, message(2, from: "Yael", body: "See you then.")], subject: "Plan",
            appearance: { _ in .light }, allowsRemoteContent: [redirecting.id],
            attachmentData: { _, _ in Data() })

        let text = try #require(PDFDocument(data: data)?.string)
        #expect(text.contains("Thursday works for me."))
        #expect(text.contains("See you then."))
    }

    /// Stands between a web view and its print page, so a test hears what the page answers about a navigation WebKit
    /// itself asks about. A `WKNavigationAction` or `WKFrameInfo` a test makes for itself has nothing of WebKit's
    /// behind it, and the test process traps as one is released.
    private final class Asked: NSObject, WKNavigationDelegate {
        private let page: PrintPage
        private let answers: AsyncStream<WKNavigationActionPolicy>
        private let answer: AsyncStream<WKNavigationActionPolicy>.Continuation

        init(_ page: PrintPage) {
            self.page = page
            (answers, answer) = AsyncStream.makeStream()
        }

        func webView(
            _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            let policy = await page.webView(webView, decidePolicyFor: navigationAction)
            answer.yield(policy)
            return policy
        }

        /// What the page answers next.
        func nextAnswer() async -> WKNavigationActionPolicy? {
            for await policy in answers { return policy }
            return nil
        }
    }

    /// The page is its web view's delegate from its document's load until its PDF is made, and once the document has
    /// loaded it lets nothing take its place: not a remote page, and not a blank one, the address its own load had.
    /// The load asked for here is one no reader started, in the main frame, as a refresh is.
    @Test(
        .timeLimit(.minutes(1)),
        arguments: ["https://example.com/elsewhere", "about:blank"])
    func onceItsDocumentHasLoadedAPrintPageLoadsNothingElse(address: String) async throws {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 1))
        let page = PrintPage(view)
        try await page.load("<p>Thursday works for me.</p>")
        #expect(view.navigationDelegate === page, "still asked, for as long as the page lives")

        let asked = Asked(page)
        view.navigationDelegate = asked
        view.load(URLRequest(url: try #require(URL(string: address))))

        #expect(await asked.nextAnswer() == .cancel)
    }

    /// A sender's own dark styles that miss their white panel, as a delivery notice's did: in dark its text turned
    /// white on white, and the PDF, whatever the screen showed, came out that way.
    private let paintedNotice = """
        <html><head><style>@media (prefers-color-scheme: dark) { .ink { color: #ffffff !important; } }</style></head>\
        <body><table width="100%" bgcolor="#ffffff"><tr><td class="ink" style="color: #0d1b4c; height: 300px">\
        Hi Idan</td></tr></table></body></html>
        """

    /// The color of the first page at `point`, in PDF points from its top left.
    private func color(of data: Data, at point: CGPoint) throws -> [Int] {
        let page = try #require(PDFDocument(data: data)?.page(at: 0))
        let box = page.bounds(for: .mediaBox)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format).image { context in
            // PDF space runs up from the bottom: flip it, then move the point to the one pixel there is.
            context.cgContext.translateBy(x: -point.x, y: box.height - point.y)
            context.cgContext.scaleBy(x: 1, y: -1)
            page.draw(with: .mediaBox, to: context.cgContext)
        }
        let cgImage = try #require(image.cgImage)
        let bytes = [UInt8](try #require(cgImage.dataProvider?.data as Data?))
        // Where red, green and blue sit in the pixel's four bytes.
        let alphaFirst = [.first, .premultipliedFirst, .noneSkipFirst].contains(cgImage.alphaInfo)
        let little = cgImage.byteOrderInfo == .order32Little
        let order = alphaFirst ? (little ? [2, 1, 0] : [1, 2, 3]) : (little ? [3, 2, 1] : [0, 1, 2])
        return order.map { Int(bytes[$0]) }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [UIUserInterfaceStyle.light, .dark])
    func eachMessagePrintsInTheAppearanceItShowsIn(style: UIUserInterfaceStyle) async throws {
        let notice = Message(
            id: Message.ID(accountID: AccountID(rawValue: "a"), messageID: "fetch"), threadID: "t",
            from: Contact(name: "Fetch", address: "notifications@example.com"), to: [], subject: "Your package",
            date: Date(timeIntervalSince1970: 1_800_000_000), body: MessageBody(html: paintedNotice))
        let data = try await ConversationPDF.data(
            for: [notice], subject: "Your package", appearance: { _ in style }, allowsRemoteContent: [],
            attachmentData: { _, _ in Data() })

        let margin = try color(of: data, at: CGPoint(x: 10, y: 10))
        let panel = try color(of: data, at: CGPoint(x: 300, y: 280))
        switch style {
        case .dark:
            #expect(margin.allSatisfy { (20...36).contains($0) }, "the page is the dark card: \(margin)")
            #expect(panel.allSatisfy { (35...55).contains($0) }, "the white panel is turned dark: \(panel)")
        default:
            #expect(margin == [255, 255, 255])
            #expect(panel.allSatisfy { $0 > 245 }, "the sender's dark styles stay out of a light page: \(panel)")
        }
    }

    /// A newsletter's tracking pixel can take its server seconds to answer, and the document's load waits for it. The
    /// PDF waits only for what the page shows: the photo is in it, and the pixel that never answers holds nothing up.
    @Test(.timeLimit(.minutes(1)))
    func aTrackingPixelDoesntHoldUpThePDFButAPhotoDoes() async throws {
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let data = try await newsletterPDF(
            #"<img src="cid:late" style="display: block; width: 100%; height: 600px">"#,
            late: MailCore.Attachment(
                id: "late", filename: "photo.png", mimeType: "image/png", size: 68, contentID: "late", isInline: true),
            data: photo)

        let shown = try color(of: data, at: CGPoint(x: 300, y: 450))
        #expect(shown[0] > 200 && shown[1] < 80 && shown[2] < 80, "the photo is in the PDF: \(shown)")
    }

    /// The page is parsed without waiting for its stylesheets, which can bring its colors, fonts and layout.
    @Test(.timeLimit(.minutes(1)))
    func aStylesheetThatComesLateStillStylesThePDF() async throws {
        let data = try await newsletterPDF(
            #"<link rel="stylesheet" href="cid:late"><div class="panel" style="height: 600px"></div>"#,
            late: MailCore.Attachment(
                id: "late", filename: "style.css", mimeType: "text/css", size: 40, contentID: "late", isInline: true),
            data: Data(".panel { background-color: #0000ff; }".utf8))

        let shown = try color(of: data, at: CGPoint(x: 300, y: 450))
        #expect(shown[0] < 80 && shown[1] < 80 && shown[2] > 200, "the panel is styled: \(shown)")
    }

    /// The PDF of a newsletter whose `body` loads the part `late`, which comes a moment late, and a tracking pixel
    /// that never comes: ten minutes, which the tests' time limit doesn't wait out.
    private func newsletterPDF(_ body: String, late: MailCore.Attachment, data: Data) async throws -> Data {
        let pixel = MailCore.Attachment(
            id: "pixel", filename: "pixel.gif", mimeType: "image/gif", size: 43, contentID: "pixel", isInline: true)
        let html = #"<html><body>\#(body)<img src="cid:pixel" width="1" height="1"></body></html>"#
        let newsletter = Message(
            id: Message.ID(accountID: AccountID(rawValue: "a"), messageID: "news"), threadID: "t",
            from: Contact(name: "News", address: "news@example.com"), subject: "This week",
            date: Date(timeIntervalSince1970: 1_800_000_000), body: MessageBody(html: html), attachments: [late, pixel])
        return try await ConversationPDF.data(
            for: [newsletter], subject: "This week", appearance: { _ in .light }, allowsRemoteContent: [],
            attachmentData: { attachment, _ in
                try await Task.sleep(for: attachment.id == "late" ? .milliseconds(500) : .seconds(600))
                return data
            })
    }
}
