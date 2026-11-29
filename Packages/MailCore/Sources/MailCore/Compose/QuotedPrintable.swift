import Foundation

/// Text as an outgoing message carries it (RFC 2045 §6): quoted-printable when it is mostly ASCII, so its source
/// still reads as words and no filter takes it for a hidden body, and base64 when it is mostly anything else, as
/// Hebrew is, where quoted-printable would triple it.
enum TextEncoding {
    /// The `Content-Transfer-Encoding` and the encoded lines of `text`, whose own lines end in CRLF once decoded,
    /// the form the standard gives text.
    static func encoded(_ text: String) -> (encoding: String, lines: [String]) {
        let lines = text.textLines.map { Array($0.utf8) }
        let bytes = lines.reduce(0) { $0 + $1.count }
        let escaped = lines.reduce(0) { $0 + $1.count { !QuotedPrintable.isLiteral($0) } }
        // Quoted-printable spends three characters on a byte it escapes, base64 four on every three bytes.
        if escaped * 6 <= bytes { return ("quoted-printable", lines.flatMap(QuotedPrintable.lines(of:))) }
        let canonical = Data(lines.joined(separator: [0x0D, 0x0A]))
        return ("base64", [canonical.base64EncodedString(options: MIMEWriter.base64Lines)])
    }
}

/// The quoted-printable encoding (RFC 2045 §6.7).
enum QuotedPrintable {
    /// Printable ASCII goes as it is, all but the `=` that starts an escape. Space and tab do too, except at a
    /// line's end, which `lines(of:)` sees to.
    static func isLiteral(_ byte: UInt8) -> Bool {
        (byte >= 0x20 && byte <= 0x7E && byte != UInt8(ascii: "=")) || byte == 0x09
    }

    /// One line of text as encoded lines of at most 76 characters, each but the last ending in the `=` that joins
    /// it to the next.
    static func lines(of line: [UInt8]) -> [String] {
        var lines: [String] = []
        var current: [UInt8] = []
        let from = Array("From ".utf8)
        for (index, byte) in line.enumerated() {
            let isLast = index == line.count - 1
            // White space at a line's end is escaped, since relays trim it; so is what a mail store or SMTP would
            // read as its own: an encoded line that starts with "From ", or one that is a lone dot.
            var literal =
                isLiteral(byte) && !(isLast && (byte == 0x20 || byte == 0x09))
                && !(line.count == 1 && byte == UInt8(ascii: "."))
            // The line's last token may fill it; any other leaves room for the `=`.
            if current.count + (literal ? 1 : 3) > (isLast ? 76 : 75) {
                lines.append(String(decoding: current, as: UTF8.self) + "=")
                current = []
            }
            if current.isEmpty, line[index...].starts(with: from) { literal = false }
            current += literal ? [byte] : escape(byte)
        }
        return lines + [String(decoding: current, as: UTF8.self)]
    }

    private static func escape(_ byte: UInt8) -> [UInt8] {
        let digits = Array("0123456789ABCDEF".utf8)
        return [UInt8(ascii: "="), digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]]
    }
}
