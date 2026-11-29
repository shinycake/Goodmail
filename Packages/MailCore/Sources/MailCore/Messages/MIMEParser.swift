public import Foundation

extension MIMEPart {
    /// Parses a raw RFC 5322 message, as IMAP's `BODY[]` or Graph's `$value` return it: headers unfolded and their
    /// encoded words decoded, multiparts split, and each leaf's transfer encoding undone. Part IDs follow IMAP's
    /// section numbers (RFC 3501 §6.4.5), so a part can be fetched again on its own: a multipart's children are `1`,
    /// `2`, and theirs `1.1`; a message that isn't multipart is part `1`.
    public init(parsing raw: Data) {
        let entity = MIMEEntity(Array(raw)[...])
        self.init(entity, partID: entity.boundary == nil ? "1" : "", depth: 0)
    }

    /// One header of a raw message, read without taking its body apart.
    public static func header(_ name: String, ofMessage raw: Data) -> String? {
        MIMEEntity(Array(raw)[...]).header(name)
    }

    /// Real mail nests a handful of multiparts. One nested deeper than this is made to exhaust the stack.
    private static let deepestNesting = 32

    private init(_ entity: MIMEEntity, partID: String, depth: Int) {
        let contentType = entity.contentType
        let children: [MIMEPart]
        let data: Data?
        // A multipart that names no boundary can't be split, so it is read as the text it would otherwise hide.
        // So is one nested too deep.
        let mimeType: String
        if let boundary = entity.boundary, depth < Self.deepestNesting {
            children = MIMEEntity.parts(of: entity.body, boundary: boundary).enumerated().map { index, child in
                MIMEPart(child, partID: partID.isEmpty ? "\(index + 1)" : "\(partID).\(index + 1)", depth: depth + 1)
            }
            data = nil
            mimeType = contentType.mimeType
        } else {
            children = []
            data = entity.decodedBody
            mimeType = contentType.isMultipart ? "text/plain" : contentType.mimeType
        }
        self.init(
            partID: partID,
            mimeType: mimeType,
            headers: entity.headers,
            filename: entity.filename ?? "",
            data: data,
            size: data?.count ?? 0,
            parts: children
        )
    }
}

/// One entity's headers and raw body (RFC 2045).
struct MIMEEntity {
    /// The entity as it was sent, headers and body.
    let raw: ArraySlice<UInt8>
    var headers: [(name: String, value: String)]
    var body: ArraySlice<UInt8>

    init(_ bytes: ArraySlice<UInt8>) {
        let (headerEnd, bodyStart) = Self.headerEnd(in: bytes)
        raw = bytes
        headers = Self.headers(in: bytes[..<headerEnd])
        body = bytes[bodyStart...]
    }

    func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// `text/plain` when the header is missing (RFC 2045 §5.2).
    var contentType: HeaderValue { HeaderValue(header("Content-Type") ?? "text/plain") }

    /// What separates a multipart's parts, or `nil` for an entity that has no parts.
    var boundary: String? {
        let contentType = contentType
        return contentType.isMultipart ? contentType.parameters["boundary"] : nil
    }

    var filename: String? {
        header("Content-Disposition").flatMap { HeaderValue($0).parameters["filename"] }
            ?? contentType.parameters["name"]
    }

    var decodedBody: Data {
        // The encoding is the header's first word; a comment or a stray parameter after it changes nothing.
        let encoding = header("Content-Transfer-Encoding")?.lowercased()
            .split(whereSeparator: { " \t;(".contains($0) }).first
        return switch encoding {
        case "base64": LenientBase64.decode(body)
        case "quoted-printable": Self.quotedPrintable(body)
        default: Data(Self.trimmingFinalLineBreak(body))
        }
    }

    private static let whitespace: Set<UInt8> = [0x20, 0x09, 0x0D, 0x0A]

    /// Where the headers end and the body starts: after the first empty line, CRLF or bare LF.
    private static func headerEnd(in bytes: ArraySlice<UInt8>) -> (headerEnd: Int, bodyStart: Int) {
        if bytes.first == 0x0A { return (bytes.startIndex, bytes.startIndex + 1) }
        if bytes.starts(with: [0x0D, 0x0A]) { return (bytes.startIndex, bytes.startIndex + 2) }
        var index = bytes.startIndex
        while index + 1 < bytes.endIndex {
            if bytes[index] == 0x0A {
                if bytes[index + 1] == 0x0A { return (index + 1, index + 2) }
                if bytes[index + 1] == 0x0D, index + 2 < bytes.endIndex, bytes[index + 2] == 0x0A {
                    return (index + 1, index + 3)
                }
            }
            index += 1
        }
        return (bytes.endIndex, bytes.endIndex)
    }

    /// The headers a display name or a list of addresses is read from.
    private static let addressHeaders: Set<String> = [
        "from", "to", "cc", "bcc", "reply-to", "sender", "resent-from", "resent-to", "resent-cc", "resent-bcc",
    ]

    /// Unfolds continuation lines and decodes encoded words. Lines are cut at LF bytes alone, since a byte of a
    /// header's own text can read as a line break in another charset. A header that isn't plain ASCII, which the
    /// standard doesn't allow and old senders write anyway, is read as UTF-8, else in the charset the entity's
    /// Content-Type names for its text, else as Windows-1252. A plain ASCII one is read as it is: in a seven-bit
    /// charset such as UTF-7, the `+` of a date or a Message-ID would otherwise start a run of other letters.
    private static func headers(in bytes: ArraySlice<UInt8>) -> [(name: String, value: String)] {
        var fields: [(name: String, value: [UInt8])] = []
        for line in bytes.split(separator: 0x0A) {
            let trimmed = trimmingBlanks(line)
            if trimmed.isEmpty { continue }
            if line.first == 0x20 || line.first == 0x09, let last = fields.indices.last {
                // A header folded right after its colon has nothing yet for the fold's space to stand between.
                fields[last].value += (fields[last].value.isEmpty ? [] : [0x20]) + trimmed
            } else if let colon = trimmed.firstIndex(of: UInt8(ascii: ":")) {
                let name = String(decoding: trimmingBlanks(trimmed[..<colon]), as: UTF8.self)
                fields.append((name, Array(trimmingBlanks(trimmed[(colon + 1)...]))))
            }
        }
        let charset = fields.first { $0.name.caseInsensitiveCompare("Content-Type") == .orderedSame }
            .flatMap { HeaderValue(String(decoding: $0.value, as: UTF8.self)).parameters["charset"] }
        return fields.map { name, value in
            let isPlain = value.allSatisfy { $0 < 0x80 && $0 != 0x1B }
            let text =
                isPlain
                ? String(decoding: value, as: UTF8.self)
                : TextDecoding.string(from: Data(value), declaredCharset: charset)
            let isAddresses = addressHeaders.contains(name.lowercased())
            return (name, isAddresses ? EncodedWords.decodeAddresses(text) : EncodedWords.decode(text))
        }
    }

    /// `bytes` without the spaces, tabs and CRs at its ends.
    private static func trimmingBlanks(_ bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        let blank: Set<UInt8> = [0x20, 0x09, 0x0D]
        guard let first = bytes.firstIndex(where: { !blank.contains($0) }),
            let last = bytes.lastIndex(where: { !blank.contains($0) })
        else { return [] }
        return bytes[first...last]
    }

    /// The entities between `--boundary` lines, up to `--boundary--`. Preamble and epilogue are dropped.
    static func parts(of body: ArraySlice<UInt8>, boundary: String) -> [MIMEEntity] {
        let delimiter = Array("--\(boundary)".utf8)
        var parts: [MIMEEntity] = []
        var partStart: Int?
        var lineStart = body.startIndex
        while lineStart < body.endIndex {
            let lineEnd = body[lineStart...].firstIndex(of: 0x0A) ?? body.endIndex
            let line = body[lineStart..<lineEnd]
            let rest = line.dropFirst(delimiter.count)
            // A delimiter line holds the boundary, `--` when it closes, and only whitespace after (RFC 2046 §5.1.1).
            if line.starts(with: delimiter), Self.isDelimiterTail(rest) {
                if let start = partStart {
                    // The line break before a delimiter belongs to the delimiter (RFC 2046 §5.1.1).
                    parts.append(MIMEEntity(trimmingFinalLineBreak(body[start..<lineStart])))
                }
                if rest.starts(with: [0x2D, 0x2D]) { return parts }
                partStart = min(lineEnd + 1, body.endIndex)
            }
            lineStart = min(lineEnd + 1, body.endIndex)
        }
        // A message cut off before its closing delimiter keeps the part it was in.
        if let start = partStart, start < body.endIndex { parts.append(MIMEEntity(body[start...])) }
        return parts
    }

    private static func isDelimiterTail(_ rest: ArraySlice<UInt8>) -> Bool {
        let afterClose = rest.starts(with: [0x2D, 0x2D]) ? rest.dropFirst(2) : rest
        return afterClose.allSatisfy { whitespace.contains($0) }
    }

    private static func trimmingFinalLineBreak(_ bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var bytes = bytes
        if bytes.last == 0x0A { bytes.removeLast() }
        if bytes.last == 0x0D { bytes.removeLast() }
        return bytes
    }

    /// RFC 2045 §6.7: `=XX` is a byte, and `=` at the end of a line, with any white space a relay padded it with,
    /// joins the line to the next. An `=` with fewer than two bytes after it, at the very end, is cut short, as the
    /// start of a message that IMAP fetches for a snippet can be, and is left out. Any other `=` is itself.
    private static func quotedPrintable(_ bytes: ArraySlice<UInt8>) -> Data {
        var data = Data()
        var index = bytes.startIndex
        while index < bytes.endIndex {
            let byte = bytes[index]
            guard byte == UInt8(ascii: "=") else {
                data.append(byte)
                index += 1
                continue
            }
            let next = bytes[(index + 1)...]
            let afterPadding = next.drop { $0 == 0x20 || $0 == 0x09 }
            if afterPadding.first == 0x0A {
                index = afterPadding.startIndex + 1
            } else if afterPadding.starts(with: [0x0D, 0x0A]) {
                index = afterPadding.startIndex + 2
            } else if next.count >= 2, let value = UInt8(hexDigits: next[next.startIndex], next[next.startIndex + 1]) {
                data.append(value)
                index += 3
            } else if next.count < 2 {
                break
            } else {
                data.append(byte)
                index += 1
            }
        }
        return data
    }
}
