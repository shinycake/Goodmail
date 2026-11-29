import Foundation

extension MIMEPart {
    /// The body to read and the files the message carries. A picture the HTML shows in place is marked inline;
    /// every other file is one the reader lists.
    public func content() -> (body: MessageBody, attachments: [Attachment]) {
        let gathered = gathered()
        let body = gathered.body
        let shown = body.html.map(InlineImages.contentIDs(shownIn:)) ?? []
        let attachments = gathered.files.map { file in
            var attachment = file.attachment
            attachment.isInline = InlineImages.shows(attachment, in: shown)
            return attachment
        }
        return (body, attachments)
    }

    /// What this part and the parts under it hold, by the kind of multipart each is (RFC 2046 §5.1).
    private func gathered() -> Gathered {
        switch mimeType {
        case "multipart/alternative": alternative()
        case "multipart/related": related()
        case _ where mimeType.hasPrefix("multipart/"): Gathered(parts.map { $0.gathered() })
        default: leaf()
        }
    }

    private func leaf() -> Gathered {
        if let (piece, files) = bodyPiece { return Gathered(pieces: [piece], files: packedParts(files)) }
        // A signature over the message (`multipart/signed`) is nothing a reader opens.
        if Self.signatures.contains(mimeType) { return Gathered() }
        // A `winmail.dat` is listed as the files inside it, when its bytes are here to read them from.
        let packed = isTNEFContainer ? packedParts(packedFiles) : []
        return Gathered(files: packed.isEmpty ? [self] : packed)
    }

    /// A `winmail.dat` whose bytes are here: named or typed as one, and a TNEF stream, as every provider reads it.
    private var isTNEFContainer: Bool {
        TNEF.isContainer(mimeType: mimeType, filename: filename) && data.map(TNEF.isTNEF) == true
    }

    private func packedParts(_ files: [PackedFile]) -> [MIMEPart] {
        files.enumerated().map { packedPart($1, number: $0 + 1) }
    }

    private static let signatures: Set<String> = [
        "application/pkcs7-signature", "application/x-pkcs7-signature", "application/pgp-signature",
    ]

    /// This part as a stretch of the body: text that isn't sent as a file and whose bytes are here, and the files
    /// written into it, which `packedFiles` reads the same way.
    private var bodyPiece: (BodyPiece, files: [PackedFile])? {
        guard mimeType == "text/plain" || mimeType == "text/html", !isAttachmentDisposition, filename.isEmpty,
            let data
        else { return nil }
        let text = TextDecoding.string(from: data, declaredCharset: charset)
        if mimeType == "text/html" { return (.html(text), []) }
        let (plain, files) = UUEncoded.split(text)
        let type = HeaderValue(header("Content-Type") ?? "")
        guard type.parameters["format"]?.lowercased() == "flowed" else { return (.plain(plain), files) }
        let deletingSpaces = type.parameters["delsp"]?.lowercased() == "yes"
        return (.plain(FlowedText.unflowed(plain, deletingSpaces: deletingSpaces)), files)
    }

    /// Each part of an alternative says the same thing in another form, the richest last. The body is the last
    /// form with HTML and the last with plain text; the files are those of the form that is shown. The other
    /// forms add only what the shown one lacks: a file only the plain form carries, or a form that is no body at
    /// all, as an invitation's `text/calendar`. A form this app doesn't read, such as `text/x-amp-html` or
    /// `text/enriched`, is not a file.
    private func alternative() -> Gathered {
        let forms = parts.map { (part: $0, gathered: $0.gathered()) }
        let rich = forms.lastIndex { $0.gathered.pieces.contains { $0.html != nil } }
        let plain = forms.lastIndex { $0.gathered.pieces.contains { $0.plain != nil } }
        guard let shown = rich ?? plain else { return Gathered(forms.map(\.gathered)) }
        var gathered = forms[shown].gathered
        if let rich, let plain, rich != plain {
            gathered.pieces = [.both(plain: forms[plain].gathered.body.plain ?? "", html: gathered.body.html ?? "")]
        }
        for (index, form) in forms.enumerated() where index != shown {
            if !form.gathered.pieces.isEmpty {
                gathered.files += form.gathered.files.filter { file in
                    !gathered.files.contains { $0.filename == file.filename && $0.byteCount == file.byteCount }
                }
            } else if form.part.parts.isEmpty, !form.part.isUnreadForm {
                gathered.files += form.gathered.files
            }
        }
        return gathered
    }

    /// Another form of an alternative's body, in a type this app doesn't read.
    private var isUnreadForm: Bool {
        mimeType.hasPrefix("text/") && mimeType != "text/calendar" && filename.isEmpty && !isAttachmentDisposition
    }

    /// A related's root, the part its `start` names or else its first, is the body; the parts beside it are what
    /// the root shows, by `Content-ID`. Text beside the root with no `Content-ID` is still body: senders that use
    /// related for a plain and an HTML form mean one body in two forms, and any other text reads on after the root.
    private func related() -> Gathered {
        let start = HeaderValue(header("Content-Type") ?? "").parameters["start"]?
            .trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
        let root = start.flatMap { start in parts.firstIndex { $0.contentID == start } } ?? parts.startIndex
        var gathered = Gathered(
            parts.enumerated().map { index, part in
                index == root || part.contentID == nil || !part.parts.isEmpty || part.isTNEFContainer
                    ? part.gathered() : Gathered(files: [part])
            })
        if gathered.pieces.count == 2 {
            switch (gathered.pieces[0], gathered.pieces[1]) {
            case (.plain(let plain), .html(let html)), (.html(let html), .plain(let plain)):
                gathered.pieces = [.both(plain: plain, html: html)]
            default: break
            }
        }
        return gathered
    }

    /// How many bytes this part's content is: of the bytes here, or else as the server counted them.
    private var byteCount: Int { data?.count ?? size }

    /// This part as a file. Whether the body shows it in place is `content()`'s to say.
    private var attachment: Attachment {
        Attachment(
            id: partID,
            filename: filename.isEmpty ? unnamedFilename : filename,
            mimeType: mimeType,
            size: byteCount,
            contentID: contentID,
            fetchToken: fetchToken
        )
    }

    /// A name for a part sent without one, with the extension its type goes by so it opens: a message attached
    /// whole is named for its subject, as a forward names it.
    private var unnamedFilename: String {
        if mimeType == "message/rfc822" {
            // Gmail hands the attached message over as parts; IMAP and Graph as its bytes.
            let subject = parts.first?.header("Subject") ?? data.flatMap { MIMEPart.header("Subject", ofMessage: $0) }
            return Draft.emlName(subject ?? "", untitled: "Message")
        }
        return Self.unnamedFilenames[mimeType] ?? "Attachment"
    }

    private static let unnamedFilenames: [String: String] = [
        "text/calendar": "Invitation.ics", "application/ics": "Invitation.ics", "text/vcard": "Contact.vcf",
        "text/x-vcard": "Contact.vcf", "message/delivery-status": "Delivery Status.txt",
        "message/disposition-notification": "Read Receipt.txt", "text/rfc822-headers": "Original Headers.txt",
        "text/plain": "Attachment.txt", "text/html": "Attachment.html", "text/csv": "Attachment.csv",
        "application/pdf": "Attachment.pdf", "application/zip": "Attachment.zip", "application/json": "Attachment.json",
        "image/jpeg": "Image.jpg", "image/png": "Image.png", "image/gif": "Image.gif", "image/heic": "Image.heic",
        "image/webp": "Image.webp", "image/svg+xml": "Image.svg", "image/tiff": "Image.tiff", "image/bmp": "Image.bmp",
        "audio/mpeg": "Audio.mp3", "audio/mp4": "Audio.m4a", "audio/wav": "Audio.wav", "video/mp4": "Video.mp4",
        "video/quicktime": "Video.mov",
    ]
}

/// One stretch of a body, in the forms its sender wrote it.
private enum BodyPiece {
    case plain(String)
    case html(String)
    case both(plain: String, html: String)

    var plain: String? {
        switch self {
        case .plain(let plain), .both(let plain, _): plain
        case .html: nil
        }
    }

    var html: String? {
        switch self {
        case .html(let html), .both(_, let html): html
        case .plain: nil
        }
    }

    /// The stretch as plain text: its own, or else its HTML's words.
    var asPlain: String {
        switch self {
        case .plain(let plain), .both(let plain, _): plain
        case .html(let html): HTMLEntities.plainText(fromHTML: html)
        }
    }

    /// The stretch as HTML: its own, or else its plain text with its lines and spacing kept.
    var asHTML: String {
        switch self {
        case .html(let html), .both(_, let html): html
        case .plain(let plain): "<div style=\"white-space: pre-wrap\">\(HTMLText.lines(plain))</div>"
        }
    }
}

/// What a part of a message and the parts under it hold: the stretches of its body in reading order, and its files.
private struct Gathered {
    var pieces: [BodyPiece] = []
    var files: [MIMEPart] = []

    init(pieces: [BodyPiece] = [], files: [MIMEPart] = []) {
        self.pieces = pieces
        self.files = files
    }

    /// Parts read one after another, as a mixed message's are.
    init(_ parts: [Gathered]) {
        pieces = parts.flatMap(\.pieces)
        files = parts.flatMap(\.files)
    }

    /// The whole body. Mixed messages can carry several stretches, as a body, a file and a list's footer; all are
    /// kept, in order. When only some of them have a form, the others are given it, so neither form of the body is
    /// missing a stretch of the message.
    var body: MessageBody {
        MessageBody(
            html: pieces.contains { $0.html != nil } ? pieces.map(\.asHTML).joined(separator: "<br>") : nil,
            plain: pieces.contains { $0.plain != nil } ? pieces.map(\.asPlain).joined(separator: "\n\n") : nil)
    }
}
