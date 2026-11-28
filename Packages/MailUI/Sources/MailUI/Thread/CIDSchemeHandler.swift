import MailCore
import WebKit

/// The parts of one message that a `cid:` URL in its body can name: those with a `Content-ID`. Nothing else about
/// the message reaches its page, so a message whose labels or attachment list changed still has the same parts.
nonisolated struct InlineParts: Equatable {
    let message: Message.ID
    let parts: [Attachment]

    init(of message: Message) {
        self.message = message.id
        parts = message.attachments.filter { $0.contentID != nil }
    }

    /// The part a `cid:` URL names, by the `Content-ID` after its scheme, percent-decoded.
    func part(for url: URL?) -> Attachment? {
        guard let url, url.scheme?.lowercased() == "cid",
            let contentID = String(url.absoluteString.dropFirst("cid:".count)).removingPercentEncoding
        else { return nil }
        // A Content-ID names its part whatever its letters' case, as `InlineImages` reads it.
        return parts.first { $0.contentID?.caseInsensitiveCompare(contentID) == .orderedSame }
    }
}

/// Serves `cid:` URLs from the message's inline parts.
final class CIDSchemeHandler: NSObject, WKURLSchemeHandler {
    /// The parts of the message the web view shows; set with each message by the view that took the web view.
    var inline: InlineParts?
    /// Fetches a part a `cid:` URL names; set by the view that takes the web view.
    var attachmentData: ((Attachment, Message.ID) async throws -> Data)?
    private var running: [ObjectIdentifier: Task<Void, Never>] = [:]

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let key = ObjectIdentifier(task)
        guard let inline, let attachmentData, let attachment = inline.part(for: task.request.url) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        running[key] = Task {
            defer { running[key] = nil }
            do {
                let data = try await attachmentData(attachment, inline.message)
                guard !Task.isCancelled, let url = task.request.url else { return }
                task.didReceive(
                    URLResponse(
                        url: url, mimeType: attachment.mimeType, expectedContentLength: data.count,
                        textEncodingName: nil))
                task.didReceive(data)
                task.didFinish()
            } catch {
                if !Task.isCancelled { task.didFailWithError(error) }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        running.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }
}
