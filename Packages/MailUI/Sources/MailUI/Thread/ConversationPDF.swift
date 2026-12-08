import MailCore
import UIKit
import WebKit

/// A conversation as a paged PDF, for printing or sharing: each message laid out by its own off-screen web view
/// (so one sender's styles never reach another's), with the same rules as the reader: no email JavaScript, and no
/// remote loads unless the reader allowed them for that message (ADR-003). Each message comes out in the appearance
/// it shows in on screen, light or dark, with the reader's palette and script, so the PDF looks like its card. Each
/// web view renders its message as one tall PDF page (`WKWebView.pdf`), which is cut into paper-sized pages.
/// WebKit's print formatter isn't used: in the app it waits on the web process of a view that isn't in a window,
/// holding the main thread forever.
@MainActor
enum ConversationPDF {
    enum Failure: Error {
        /// WebKit's PDF of a message couldn't be read back, so the conversation would print without it.
        case unreadableMessagePDF
    }

    /// A page of the reader's region: US Letter where that is the paper, A4 elsewhere, with half-inch margins.
    static var paper: CGRect {
        let letterRegions: Set<String> = ["US", "CA", "MX", "PH", "CL", "CO", "VE", "GT", "CR", "PR"]
        let isLetter = Locale.current.region.map { letterRegions.contains($0.identifier) } ?? false
        return isLetter ? CGRect(x: 0, y: 0, width: 612, height: 792) : CGRect(x: 0, y: 0, width: 595, height: 842)
    }

    /// The sheet a message prints on, around its page: white in light, the reader's dark card in dark. A painted body's
    /// own page is a shade lighter in dark, as its sheet is on the card.
    static func sheet(_ appearance: ForcedAppearance) -> UIColor {
        guard appearance == .dark else { return .white }
        let channels = ReaderColors.darkCard.map { CGFloat($0) / 255 }
        return UIColor(red: channels[0], green: channels[1], blue: channels[2], alpha: 1)
    }

    static func data(
        for messages: [Message],
        subject: String,
        appearance: (Message.ID) -> UIUserInterfaceStyle,
        allowsRemoteContent: Set<Message.ID>,
        attachmentData: @escaping (Attachment, Message.ID) async throws -> Data
    ) async throws -> Data {
        let paper = paper
        let printable = paper.insetBy(dx: 36, dy: 36)
        // One tall page per message, kept with its document: a CGPDFPage doesn't keep the document it came from.
        var rendered: [(document: CGPDFDocument, page: CGPDFPage, sheet: UIColor)] = []
        for (index, message) in messages.enumerated() {
            try Task.checkCancellation()
            let allows = allowsRemoteContent.contains(message.id)
            let forced: ForcedAppearance = appearance(message.id) == .dark ? .dark : .light
            let html = PrintDocument.html(
                for: message, subject: index == 0 ? subject : nil,
                dateText: message.date.formatted(date: .long, time: .shortened), appearance: forced,
                allowsRemoteContent: allows)
            let page = try await loadedPage(
                html, message: message, appearance: forced, width: printable.width, allowsRemoteContent: allows,
                attachmentData: attachmentData)
            let pdf = try await page.pdf()
            // WebKit returned a PDF, so it parses; if it ever doesn't, the export fails rather than drop a message.
            guard let document = CGDataProvider(data: pdf as CFData).flatMap(CGPDFDocument.init),
                let page = document.page(at: 1)
            else { throw Failure.unreadableMessagePDF }
            rendered.append((document, page, sheet(forced)))
        }
        return UIGraphicsPDFRenderer(bounds: paper).pdfData { context in
            for message in rendered {
                draw(message.page, onto: context, sheet: message.sheet, printable: printable)
            }
        }
    }

    /// Cuts one tall page into as many paper pages as it fills, each showing the next slice in the printable area on
    /// `sheet`, so a dark message's margins are dark too.
    private static func draw(
        _ page: CGPDFPage, onto context: UIGraphicsPDFRendererContext, sheet: UIColor, printable: CGRect
    ) {
        let box = page.getBoxRect(.mediaBox)
        guard box.width > 0, box.height > 0 else { return }
        let scale = printable.width / box.width
        let height = box.height * scale
        var offset: CGFloat = 0
        repeat {
            context.beginPage()
            let cg = context.cgContext
            sheet.setFill()
            context.fill(context.format.bounds)
            cg.saveGState()
            cg.clip(to: printable)
            // PDF space runs up from the bottom; the page's top goes `offset` above the printable area's top.
            cg.translateBy(x: printable.minX, y: printable.minY - offset + height)
            cg.scaleBy(x: scale, y: -scale)
            cg.translateBy(x: -box.minX, y: -box.minY)
            cg.drawPDFPage(page)
            cg.restoreGState()
            offset += printable.height
        } while offset < height
    }

    /// A page off screen with `html` loaded, its `cid:` images included and our script, answered for `appearance`,
    /// run over it.
    private static func loadedPage(
        _ html: String, message: Message, appearance: ForcedAppearance, width: CGFloat, allowsRemoteContent: Bool,
        attachmentData: @escaping (Attachment, Message.ID) async throws -> Data
    ) async throws -> PrintPage {
        let cid = CIDSchemeHandler()
        cid.attachmentData = attachmentData
        cid.inline = InlineParts(of: message)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = MessageWebViewPool.dataStore
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.setURLSchemeHandler(cid, forURLScheme: "cid")
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: appearance.apply(to: MessageScript.source(for: .paper)), injectionTime: .atDocumentEnd,
                forMainFrameOnly: true,
                in: PreparedWebView.world))
        // A rule list that fails to compile is left out: the document's content security policy still blocks
        // remote loads, so the block fails closed, as in the reader.
        if !allowsRemoteContent, let blocker = await RemoteContentBlocker.shared.ruleList() {
            configuration.userContentController.add(blocker)
        }
        // The script says when the page has what it shows, which a tracking pixel can leave the document's load
        // seconds behind. The controller holds its handler, which holds the page weakly.
        let script = MessageHandler()
        configuration.userContentController.add(
            script, contentWorld: PreparedWebView.world, name: MessageScript.handlerName)
        // As short as can be, so the content sets the height of its PDF and no blank paper follows a short message.
        let page = PrintPage(
            WKWebView(frame: CGRect(x: 0, y: 0, width: width, height: 1), configuration: configuration))
        script.onMessage = { [weak page] report in
            if MessageReport(report) == .ready { page?.showsItsContent() }
        }
        try await page.load(html)
        return page
    }
}

/// One message's page off screen, from its one document's load to its PDF. It is the web view's navigation delegate
/// for all of that time, which is why it holds the view: only the document it was asked for loads, and once that has,
/// nothing does (`BodyNavigation`), so a message that sends its page elsewhere, as with a
/// `<meta http-equiv="refresh">`, still prints as the message.
final class PrintPage: NSObject, WKNavigationDelegate {
    private let view: WKWebView
    private var document = Document.notAsked

    /// How far the page's one document has come.
    private enum Document {
        /// Not asked for yet. Nothing loads.
        case notAsked
        /// Loading, the only time the page lets a navigation through, with whoever waits for it.
        case loading(CheckedContinuation<Void, any Error>)
        /// It loaded, failed or was stopped, or the script said it shows its content, and whoever waited was told.
        /// Nothing loads any more.
        case ended
    }

    init(_ view: WKWebView) {
        self.view = view
        super.init()
        view.navigationDelegate = self
    }

    /// Loads `html` and returns once it has finished, or once its script says the page shows its content, or throws
    /// what stopped it, a cancelled task included.
    func load(_ html: String) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiting in
                document = .loading(waiting)
                view.loadHTMLString(html, baseURL: nil)
            }
        } onCancel: {
            // The handler runs off the main actor. This hop's only effect is to resume the continuation above with
            // a CancellationError, which the awaiting caller owns, so the hop needs no handle of its own.
            Task { @MainActor in self.cancel() }
        }
    }

    /// The page as one tall PDF page.
    func pdf() async throws -> Data {
        try await view.pdf(configuration: WKPDFConfiguration())
    }

    /// The document's load ended with `result`, which whoever waits for it gets, once.
    private func end(_ result: Result<Void, any Error>) {
        guard case .loading(let waiting) = document else { return }
        document = .ended
        waiting.resume(with: result)
    }

    /// The page has its fonts and the images it shows, so whoever waits needn't wait for the rest of its loads.
    func showsItsContent() {
        end(.success(()))
    }

    /// Stops the load and resumes the waiting caller with `CancellationError`, unless it already ended.
    private func cancel() {
        view.stopLoading()
        end(.failure(CancellationError()))
    }

    private var awaitsDocument: Bool {
        if case .loading = document { true } else { false }
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        BodyNavigation(navigationAction, awaitsBody: awaitsDocument) == .load ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        end(.success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        end(.failure(error))
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
    ) {
        end(.failure(error))
    }
}
