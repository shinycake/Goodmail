public import Foundation

/// Writes a draft as an RFC 5322 message: UTF-8 throughout, `multipart/alternative` with plain text and HTML, the
/// HTML inside `multipart/related` with the pictures it shows, all of it inside `multipart/mixed` with the files when
/// there are any, and the threading headers replies need.
public enum MIMEWriter {
    /// The header that carries the message's own `Message-ID` again, for a service that replaces that one.
    public static let sentIDHeader = "X-Goodmail-Message-ID"

    /// The header on each file and picture that names the draft's file it was written from, as Gmail's own
    /// `X-Attachment-Id` names its files. A draft reopened from its saved copy finds its files there by it.
    static let fileIDHeader = "X-Attachment-Id"

    /// Base64 in the 76-character lines RFC 2045 asks for.
    static let base64Lines: Data.Base64EncodingOptions = [
        .lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed,
    ]

    /// The `Date:` header is written in `timeZone`, the writer's own, as every mail app writes it: a recipient's app
    /// shows the time in theirs either way, and the offset tells them where it was sent from.
    /// `limit` is the most bytes the provider takes. Quoted pictures that would take the message past it are left
    /// out, each that still fits kept: a gap in the quote is no reason for a reply not to go. Files are never left
    /// out; a message too big with them is the provider's to refuse.
    public static func message(
        for draft: Draft, from: Contact, date: Date, in timeZone: TimeZone = .current, messageID: String,
        atMost limit: Int = .max, boundary: String = "goodmail-\(UUID().uuidString)"
    ) -> Data {
        let stamp = rfc5322Date(date, in: timeZone)
        let write = { (draft: Draft) in
            written(draft, from: from, date: stamp, messageID: messageID, boundary: boundary)
        }
        let whole = write(draft)
        let pictures = shownPictures(of: draft)
        guard whole.count > limit, !pictures.isEmpty else { return whole }
        var fitting = draft
        fitting.inlineImages = []
        var room = limit - write(fitting).count
        for picture in pictures {
            // What the picture adds: its bytes as base64 lines, and at most this much of headers.
            let cost = (picture.data?.count ?? 0) * 7 / 5 + 1000
            guard cost <= room else { continue }
            room -= cost
            fitting.inlineImages.append(picture)
        }
        return write(fitting)
    }

    private static func written(_ draft: Draft, from: Contact, date: String, messageID: String, boundary: String)
        -> Data
    {
        var lines = [
            header("From", [mailbox(from)]),
            "Date: \(date)",
            "Message-ID: <\(messageID)>",
            // Gmail's API sends under a Message-ID of its own and keeps this one, so a send whose answer was lost
            // can still be found among the sent mail.
            "\(sentIDHeader): <\(messageID)>",
        ]
        // The provider delivers to Bcc and removes the header from what others receive.
        for (name, contacts) in [("To", draft.to), ("Cc", draft.cc), ("Bcc", draft.bcc)] where !contacts.isEmpty {
            lines.append(header(name, contacts.map(mailbox), separator: ", "))
        }
        lines.append(textHeader("Subject", draft.subject))
        if let inReplyTo = draft.inReplyTo.flatMap(reference) { lines.append(header("In-Reply-To", [[inReplyTo]])) }
        let references = draft.references.compactMap(reference)
        if !references.isEmpty { lines.append(header("References", [references])) }
        lines.append("MIME-Version: 1.0")
        lines += content(of: draft, boundary: boundary).lines
        lines.append("")
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    /// One part of the message: a leaf with its own headers and encoded body, or several parts between boundaries.
    private indirect enum Part {
        case leaf(headers: [String], body: [String])
        /// `parameters` are the `Content-Type`'s own, such as `multipart/related`'s `type`.
        case multipart(subtype: String, parameters: [String] = [], boundary: String, parts: [Part])

        var lines: [String] {
            switch self {
            case .leaf(let headers, let body):
                return headers + [""] + body
            case .multipart(let subtype, let parameters, let boundary, let parts):
                let type = (["multipart/\(subtype)"] + parameters + ["boundary=\"\(boundary)\""])
                return ["Content-Type: " + type.joined(separator: ";\r\n ")] + [""]
                    + parts.flatMap { ["--\(boundary)"] + $0.lines } + ["--\(boundary)--"]
            }
        }
    }

    /// The boundaries all start with `boundary` and end each in its own way, so none is the start of another: a
    /// reader that matches boundaries by how they start (RFC 2046 §5.1.1 warns of them) still tells them apart.
    private static func content(of draft: Draft, boundary: String) -> Part {
        var forms = [text("plain", plainText(draft)), text("html", html(draft))]
        // Forwarded files and quoted pictures are fetched before the message is written; any still missing are
        // left out.
        let pictures = shownPictures(of: draft).compactMap { picture in
            picture.data.map { file(picture, $0, disposition: "inline", contentID: picture.contentID) }
        }
        if !pictures.isEmpty {
            forms[1] = .multipart(
                subtype: "related", parameters: ["type=\"text/html\""], boundary: "\(boundary)-rel",
                parts: [forms[1]] + pictures)
        }
        let alternative = Part.multipart(subtype: "alternative", boundary: "\(boundary)-alt", parts: forms)
        let files = draft.attachments.compactMap { attachment in
            attachment.data.map { file(attachment, $0, disposition: "attachment", contentID: nil) }
        }
        guard !files.isEmpty else { return alternative }
        return .multipart(subtype: "mixed", boundary: "\(boundary)-mix", parts: [alternative] + files)
    }

    /// The draft's pictures that its HTML shows, each by a `Content-ID` that can be written in a header. A picture
    /// whose quote was since taken out is not sent along unseen.
    static func shownPictures(of draft: Draft) -> [DraftAttachment] {
        guard !draft.inlineImages.isEmpty else { return [] }
        let shown = InlineImages.contentIDs(shownIn: html(draft))
        return draft.inlineImages.filter { picture in
            guard let id = picture.contentID else { return false }
            return shown.contains(id.lowercased()) && id.wholeMatch(of: /[!-;=?-~]+/) != nil
        }
    }

    private static func text(_ subtype: String, _ text: String) -> Part {
        let (encoding, lines) = TextEncoding.encoded(text)
        return .leaf(
            headers: ["Content-Type: text/\(subtype); charset=\"UTF-8\"", "Content-Transfer-Encoding: \(encoding)"],
            body: lines)
    }

    private static func file(_ file: DraftAttachment, _ data: Data, disposition: String, contentID: String?) -> Part {
        let (encoding, body) = encoded(data, as: file.mimeType)
        return .leaf(
            headers: fileHeaders(type: file.mimeType, disposition: disposition, filename: file.filename)
                + (contentID.map { ["Content-ID: <\($0)>"] } ?? [])
                + ["\(fileIDHeader): \(file.id.uuidString)", "Content-Transfer-Encoding: \(encoding)"],
            body: [body])
    }

    /// A file's transfer encoding and its body. A message attached whole goes as it is when it is 7-bit text, as
    /// RFC 2046 asks of `message/rfc822`; one with 8-bit bytes or overlong lines goes as base64, which every reader
    /// opens, since `8bit` would need every server on the way to accept 8BITMIME.
    static func encoded(_ data: Data, as mimeType: String) -> (encoding: String, body: String) {
        if mimeType.caseInsensitiveCompare("message/rfc822") == .orderedSame, let text = sevenBitText(data) {
            return ("7bit", text)
        }
        return ("base64", data.base64EncodedString(options: base64Lines))
    }

    /// `data` with CRLF line endings, or `nil` unless it is 7-bit with lines of at most 998 characters.
    private static func sevenBitText(_ data: Data) -> String? {
        guard data.allSatisfy({ $0 > 0 && $0 < 0x80 }) else { return nil }
        // "\r\n" is a single Character, so every line ending, bare or not, splits once.
        var lines = String(decoding: data, as: UTF8.self)
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        if lines.last?.isEmpty == true { lines.removeLast() }
        guard lines.allSatisfy({ $0.utf8.count <= 998 }) else { return nil }
        return lines.joined(separator: "\r\n")
    }

    static func plainText(_ draft: Draft) -> String {
        let body = draft.body.plain ?? ""
        guard let quote = draft.quote?.plain, !quote.isEmpty else { return body }
        return body + "\n\n" + quote
    }

    /// The draft as one HTML page: what was written, then the quote. The style sheets a forwarded message brings
    /// go in the head, where every reader that takes style sheets looks for them.
    static func html(_ draft: Draft) -> String {
        let (styles, quote) = QuotedHTML.takingStyleSheets(from: draft.quote?.html.map { "<br>\($0)" } ?? "")
        return
            "<!doctype html><html><head><meta charset=\"utf-8\">\(styles)</head><body>\(draft.body.html ?? "")\(quote)</body></html>"
    }
}
