import Foundation

/// The pictures a message's HTML shows in place: the parts its `cid:` addresses name. A part is inline because the
/// body shows it, not because its headers say so: senders give every file a `Content-ID`, and one the body doesn't
/// show would otherwise be nowhere, neither in the body nor among the files.
enum InlineImages {
    /// The Content-IDs `html` shows as pictures, lower-cased: in an image's `src`, a `background`, or a style's
    /// `url()`. A link to a part, or an `object` Apple Mail writes for a PDF, shows nothing.
    ///
    /// Read from the bytes around each `cid:`, not by a pattern over the whole page: this runs for every message
    /// with a picture each time it is read from the store, and a newsletter's HTML is large.
    static func contentIDs(shownIn html: String) -> Set<String> {
        let bytes = Array(html.utf8)
        var ids: Set<String> = []
        var index = 0
        while let scheme = Self.index(of: "cid:", in: bytes, from: index) {
            index = scheme + 4
            guard showsPicture(bytes[..<scheme]) else { continue }
            let id = bytes[index...].prefix { !idEnds.contains($0) }
            index = id.endIndex
            let text = String(decoding: id, as: UTF8.self)
            if !text.isEmpty { ids.insert((text.removingPercentEncoding ?? text).lowercased()) }
        }
        return ids
    }

    /// Whether `html` shows `attachment` in place. Its type isn't asked: a picture sent as
    /// `application/octet-stream`, as Outlook can send one, shows all the same.
    static func shows(_ attachment: Attachment, in shown: Set<String>) -> Bool {
        attachment.contentID.map { shown.contains($0.lowercased()) } ?? false
    }

    /// `attachments` marked inline where `body` shows them and listed where it doesn't, as `MIMEPart.content()`
    /// marks them. Messages stored by older versions marked them by other rules: every part with a `Content-ID`
    /// inline, or only an `image/*` one. A body that holds nothing, as one read without its text is, can't say what
    /// it shows, so its files are left as they were stored.
    static func placed(_ attachments: [Attachment], in body: MessageBody) -> [Attachment] {
        guard attachments.contains(where: { $0.contentID != nil || $0.isInline }), body.html != nil || body.plain != nil
        else { return attachments }
        let shown = body.html.map(contentIDs(shownIn:)) ?? []
        return attachments.map { attachment in
            var attachment = attachment
            attachment.isInline = shows(attachment, in: shown)
            return attachment
        }
    }

    /// The bytes that end a Content-ID in a `cid:` address: a quote, white space, or the `>` or `)` that closes
    /// what holds it.
    private static let idEnds = Set("\"' \t\r\n>)".utf8)

    /// Where `word`, in lower case, next starts in `bytes` at or after `start`, in either case.
    private static func index(of word: String, in bytes: [UInt8], from start: Int) -> Int? {
        let word = Array(word.utf8)
        guard bytes.count >= word.count, start <= bytes.count - word.count else { return nil }
        return (start...(bytes.count - word.count)).first { at in
            word.indices.allSatisfy { lowercased(bytes[at + $0]) == word[$0] }
        }
    }

    /// Whether what stands before a `cid:` address makes it a picture to show: `src=`, `background=` or `url(`,
    /// with a quote and spaces as HTML and CSS allow them.
    private static func showsPicture(_ before: ArraySlice<UInt8>) -> Bool {
        var before = before
        if before.last == UInt8(ascii: "\"") || before.last == UInt8(ascii: "'") { before.removeLast() }
        before = droppingSpaces(before)
        switch before.popLast() {
        case UInt8(ascii: "("):
            return ends(before, with: "url")
        case UInt8(ascii: "="):
            before = droppingSpaces(before)
            return ["src", "background"].contains { name in
                // The name is a whole word: `nosrc=` is not `src=`.
                ends(before, with: name) && !(before.dropLast(name.utf8.count).last.map(isWordByte) ?? false)
            }
        default:
            return false
        }
    }

    private static func droppingSpaces(_ bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var bytes = bytes
        while let last = bytes.last, last == 0x20 || last == 0x09 || last == 0x0D || last == 0x0A { bytes.removeLast() }
        return bytes
    }

    private static func ends(_ bytes: ArraySlice<UInt8>, with word: String) -> Bool {
        bytes.suffix(word.utf8.count).map(lowercased).elementsEqual(word.utf8)
    }

    private static func lowercased(_ byte: UInt8) -> UInt8 {
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ? byte | 0x20 : byte
    }

    private static func isWordByte(_ byte: UInt8) -> Bool {
        let byte = lowercased(byte)
        return (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
            || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "_")
    }
}
