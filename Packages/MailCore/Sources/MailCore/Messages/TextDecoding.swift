public import Foundation

/// Text from bytes whose label may lie.
public enum TextDecoding {
    /// Gmail hands back bodies already converted to UTF-8 while their Content-Type still names the original charset
    /// (recorded: `windows-1255`, `iso-8859-8-i`), so valid UTF-8 wins. Bytes that aren't valid UTF-8 use the
    /// declared charset, as IMAP's are, then Windows-1252, the charset of unlabeled Western mail, and Latin-1 last,
    /// which never fails. Only a charset whose bytes would pass for UTF-8 without being it is read first.
    public static func string(from data: Data, declaredCharset: String?) -> String {
        let charset = declaredCharset.map(normalized)
        if let charset, passesForUTF8(data, in: charset), let text = string(from: data, charset: charset) {
            return text
        }
        if let text = String(data: data, encoding: .utf8) ?? utf8CutShort(data, declaredCharset: charset) {
            return text
        }
        if let charset, let text = string(from: data, charset: charset) { return text }
        return String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func string(from data: Data, charset: String) -> String? {
        encoding(named: charset).flatMap { String(data: data, encoding: $0) }
    }

    /// Whether `data` in `charset` is bytes that UTF-8 would read too, as something else: the seven-bit charsets
    /// that switch alphabets with escape sequences (ISO-2022-JP, HZ, UTF-7) are all ASCII, and UTF-16 and UTF-32
    /// write a zero byte beside each Latin letter. Text that Gmail already converted holds none of their marks.
    private static func passesForUTF8(_ data: Data, in charset: String) -> Bool {
        if charset.hasPrefix("iso-2022-") { return data.contains(0x1B) }
        if charset == "hz-gb-2312" { return data.contains(UInt8(ascii: "~")) }
        if charset == "utf-7" { return data.contains(UInt8(ascii: "+")) && data.allSatisfy { $0 < 0x80 } }
        if charset.hasPrefix("utf-16") || charset.hasPrefix("utf-32") { return data.contains(0) }
        return false
    }

    /// UTF-8 that ends partway through a character, as the start of a message that IMAP fetches for a snippet can,
    /// without that last character. Read as Latin-1 instead, every character past the first in a mail's invisible
    /// preheader filler (U+034F, U+200C, no-break spaces) turns into "Í Â â". It counts as UTF-8 only when it says it
    /// is, or when it has a whole character of more than one byte too, so a Latin-1 "café" keeps its "é". Undeclared
    /// ASCII cut inside its first other character still reads as Latin-1; IMAP's snippet fetch carries the charset.
    private static func utf8CutShort(_ data: Data, declaredCharset: String?) -> String? {
        let bytes = [UInt8](data.suffix(4))
        // The last byte that starts a character, and how many bytes that character takes.
        guard let start = bytes.lastIndex(where: { $0 & 0b1100_0000 != 0b1000_0000 }) else { return nil }
        let length =
            switch bytes[start] {
            case 0b1100_0000...0b1101_1111: 2
            case 0b1110_0000...0b1110_1111: 3
            case 0b1111_0000...0b1111_0111: 4
            default: 1
            }
        guard bytes.count - start < length else { return nil }
        let whole = data.prefix(data.count - (bytes.count - start))
        guard declaredCharset == "utf-8" || whole.contains(where: { $0 >= 0b1100_0000 }),
            let text = String(data: whole, encoding: .utf8)
        else { return nil }
        return text
    }

    /// The charset a label means, lower-cased, as browsers read labels (WHATWG Encoding): mail labeled Latin-1 or
    /// ASCII is Windows-1252 in practice, whose curly quotes and dashes Latin-1 has no place for, and likewise the
    /// Turkish and simplified Chinese labels name their Windows supersets. `iso-8859-8-i` (logical order) and
    /// `iso-8859-8-e` share their bytes with `iso-8859-8`.
    static func normalized(_ label: String) -> String {
        let lower = label.trimmingCharacters(in: CharacterSet(charactersIn: "\"' \t")).lowercased()
        if let name = aliases[lower] { return name }
        if lower.hasPrefix("iso-8859-8") { return "iso-8859-8" }
        // `cp1255`, `cp-1255`, `win-1255` and `windows1255` all mean `windows-1255`.
        if let page = lower.wholeMatch(of: /(?:cp-?|win-?|windows|x-cp)(125[0-8])/) { return "windows-\(page.1)" }
        return lower
    }

    private static let aliases: [String: String] = [
        "utf8": "utf-8", "unicode-1-1-utf-8": "utf-8", "unicode-1-1-utf-7": "utf-7",
        "iso-8859-1": "windows-1252", "iso8859-1": "windows-1252", "iso_8859-1": "windows-1252",
        "latin1": "windows-1252", "l1": "windows-1252", "us-ascii": "windows-1252", "ascii": "windows-1252",
        "ansi_x3.4-1968": "windows-1252", "iso-8859-9": "windows-1254", "latin5": "windows-1254",
        "gb2312": "gb18030", "gb_2312-80": "gb18030", "gbk": "gb18030", "x-gbk": "gb18030",
        "x-sjis": "shift_jis", "sjis": "shift_jis", "ms_kanji": "shift_jis",
    ]

    private static func encoding(named name: String) -> String.Encoding? {
        #if canImport(Darwin)
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            guard cf != kCFStringEncodingInvalidId else { return nil }
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        #else
            // Linux test builds: swift-corelibs-foundation knows only the charsets `String.Encoding` names, so no
            // windows-1255.
            return String.Encoding(ianaName: name)
        #endif
    }
}
