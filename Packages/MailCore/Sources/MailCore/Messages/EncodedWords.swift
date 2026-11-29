import Foundation

/// Decodes RFC 2047 encoded words, such as `=?UTF-8?B?16nXnNeV150=?=`, in a header IMAP returns raw.
public enum EncodedWords {
    /// The text of an encoded word may hold spaces, which RFC 2047 forbids and some senders write anyway.
    private static var word: Regex<(Substring, Substring, Substring, Substring)> {
        /=\?([^?\s]+)\?([BbQq])\?([^?]*)\?=/
    }

    /// `header` with its encoded words as the text they stand for. Words in a row, with only folding between them,
    /// are one stretch of bytes when they share a charset: senders cut long text wherever a word fills up, even
    /// inside a character, so each word alone needn't be whole text.
    public static func decode(_ header: String) -> String {
        guard header.contains("=?") else { return header }
        var result = ""
        var rest = header[...]
        var run: Run?
        while let match = rest.firstMatch(of: word) {
            let gap = rest[..<match.range.lowerBound]
            // `charset*language` (RFC 2231 §5).
            let charset = match.1.prefix { $0 != "*" }.lowercased()
            let bytes = bytes(of: match.3, encoding: match.2)
            // Whitespace between two encoded words is only folding (RFC 2047 §6.2).
            if let open = run, gap.allSatisfy(\.isWhitespace) {
                if open.charset == charset {
                    run = Run(charset: charset, bytes: open.bytes + bytes)
                } else {
                    result += open.text
                    run = Run(charset: charset, bytes: bytes)
                }
            } else {
                result += (run?.text ?? "") + gap
                run = Run(charset: charset, bytes: bytes)
            }
            rest = rest[match.range.upperBound...]
        }
        return result + (run?.text ?? "") + rest
    }

    /// An address header such as `From:` with its encoded words decoded, each stretch of them written as a quoted
    /// string, so a name that holds a comma or a bracket still reads as one name: `=?UTF-8?Q?Levi=2C_Dana?= <d@x.com>`
    /// becomes `"Levi, Dana" <d@x.com>`, the form Gmail's API returns. Addresses in angle brackets stay as they are.
    static func decodeAddresses(_ header: String) -> String {
        guard header.contains("=?") else { return header }
        var result = ""
        var rest = header[...]
        while let first = rest.first {
            switch first {
            case "\"":
                // Senders that quote their encoded words (`"=?UTF-8?B?…?="`) mean them decoded all the same.
                guard let close = QuotedString.closingQuote(in: rest) else { return result + rest }
                let content = QuotedString.unescaped(rest[rest.index(after: rest.startIndex)..<close])
                result += QuotedString.quoted(decode(content))
                rest = rest[rest.index(after: close)...]
            case "<":
                let close = rest.firstIndex(of: ">") ?? rest.index(before: rest.endIndex)
                result += rest[...close]
                rest = rest[rest.index(after: close)...]
            case "(":
                // A comment's words are decoded where they stand: nothing in a comment splits a list.
                let close = rest.firstIndex(of: ")") ?? rest.index(before: rest.endIndex)
                result += decode(String(rest[...close]))
                rest = rest[rest.index(after: close)...]
            default:
                if let words = rest.prefixMatch(of: wordsInARow) {
                    result += QuotedString.quoted(decode(String(words.output)))
                    rest = rest[words.range.upperBound...]
                } else {
                    result.append(first)
                    rest = rest.dropFirst()
                }
            }
        }
        return result
    }

    private static var wordsInARow: Regex<Substring> {
        /=\?[^?\s]+\?[BbQq]\?[^?]*\?=(?:\s+=\?[^?\s]+\?[BbQq]\?[^?]*\?=)*/
    }

    /// The bytes of encoded words in a row, until what follows them says where their text ends.
    private struct Run {
        var charset: String
        var bytes: Data

        var text: String { TextDecoding.string(from: bytes, declaredCharset: charset) }
    }

    private static func bytes(of text: Substring, encoding: Substring) -> Data {
        encoding == "B" || encoding == "b" ? LenientBase64.decode(text.utf8) : quotedPrintable(text)
    }

    /// The `Q` encoding: `_` is a space, `=XX` a byte. An `=` that no two hex digits follow is itself.
    private static func quotedPrintable(_ text: Substring) -> Data {
        let bytes = Array(text.utf8)
        var data = Data()
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "="), index + 2 < bytes.count,
                let byte = UInt8(hexDigits: bytes[index + 1], bytes[index + 2])
            {
                data.append(byte)
                index += 3
            } else {
                data.append(bytes[index] == UInt8(ascii: "_") ? UInt8(ascii: " ") : bytes[index])
                index += 1
            }
        }
        return data
    }
}

extension UInt8 {
    /// The byte two hex digits spell, or `nil` when either isn't one. `UInt8(_:radix:)` would take a sign for one.
    init?(hexDigits high: UInt8, _ low: UInt8) {
        guard let high = Character(Unicode.Scalar(high)).hexDigitValue,
            let low = Character(Unicode.Scalar(low)).hexDigitValue
        else { return nil }
        self = UInt8(high << 4 | low)
    }
}
