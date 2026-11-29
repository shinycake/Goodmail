import Foundation

/// The header fields of an outgoing message: ASCII but for an address whose local part isn't, each folded to short
/// lines.
extension MIMEWriter {
    /// `name: value`, folded (RFC 5322 §2.2.3). The value is `units`, such as mailboxes, joined by `separator`, each
    /// unit its words joined by a space. A word that would take a line past 76 characters starts the next one, so a
    /// message to many people, or late in a long thread, stays far under the 998 characters a line may have, and a
    /// line with an encoded word stays within the 76 that RFC 2047 gives it. A fold falls only where the value has
    /// a space, so the header reads back as it was written, and never before an empty word, which two spaces in a
    /// row leave: the next line would be white space alone.
    static func header(_ name: String, _ units: [[String]], separator: String = ", ") -> String {
        var header = "\(name):"
        var lineLength = header.count
        for (unitIndex, unit) in units.enumerated() {
            for (wordIndex, word) in unit.enumerated() {
                let glue = wordIndex == 0 && unitIndex > 0 ? separator : " "
                if unitIndex + wordIndex > 0, !word.isEmpty, lineLength + glue.count + word.count > 76 {
                    header += glue.dropLast() + "\r\n " + word
                    lineLength = 1 + word.count
                } else {
                    header += glue + word
                    lineLength += glue.count + word.count
                }
            }
        }
        return header
    }

    /// A header of free text, such as `Subject:`: folded between its words when it is ASCII, else encoded words. So
    /// is text with a word too long for any line, as a pasted link can be, since encoded words break anywhere.
    static func textHeader(_ name: String, _ text: String) -> String {
        let text = oneLine(text).trimmingCharacters(in: .whitespaces)
        let words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        let fitsAsWritten = readsAsWritten(text) && words.allSatisfy { $0.count < 900 }
        return header(name, [fitsAsWritten ? words : encodedWords(text)])
    }

    /// Whether `text` reads back as itself when it is written into a header as it is: plain ASCII that doesn't
    /// itself spell an encoded word, which a reader would decode.
    private static func readsAsWritten(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy(\.isASCII) && !text.contains("=?")
    }

    /// The words of `Name <address>`, the name quoted or MIME-encoded as needed. A name longer than a line is
    /// encoded too, since encoded words break anywhere and a quoted name breaks nowhere.
    static func mailbox(_ contact: Contact) -> [String] {
        // An address can't hold what separates one mailbox from the next, so none can bring another along.
        let separators = CharacterSet(charactersIn: "<>,;").union(.whitespaces)
        let address = InternationalAddress.ascii(
            String(
                String.UnicodeScalarView(oneLine(contact.address).unicodeScalars.filter { !separators.contains($0) })))
        guard let name = contact.name.map(oneLine), !name.isEmpty else { return [address] }
        guard readsAsWritten(name), name.count <= 60 else { return encodedWords(name) + ["<\(address)>"] }
        let isSpecial = name.rangeOfCharacter(from: CharacterSet(charactersIn: "()<>[]:;@\\,.\"")) != nil
        return [isSpecial ? QuotedString.quoted(name) : name, "<\(address)>"]
    }

    /// Header text on one line: CR, LF and other control characters become spaces, so no value written into a
    /// header, however it arrived, can end it and start another.
    static func oneLine(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { $0.isControl ? " " : $0 }))
    }

    /// RFC 2047 encoded words for `text`, each well under the 75-character limit and a whole number of characters,
    /// as the standard asks. A character of many code points, as a family emoji is, may span two words; a reader
    /// joins them back.
    static func encodedWords(_ text: String) -> [String] {
        var words: [String] = []
        var chunk = String.UnicodeScalarView()
        var bytes = 0
        for scalar in text.unicodeScalars {
            let width = UTF8.width(scalar)
            if bytes + width > 39 {
                words.append(String(chunk))
                chunk = String.UnicodeScalarView()
                bytes = 0
            }
            chunk.append(scalar)
            bytes += width
        }
        if !chunk.isEmpty { words.append(String(chunk)) }
        return words.map { "=?UTF-8?B?\(Data($0.utf8).base64EncodedString())?=" }
    }

    /// A part's `Content-Type` and `Content-Disposition` lines, each naming the file. A name that is plain ASCII and
    /// fits on a line is quoted. Any other goes as encoded words in `name`, which the standard doesn't give a
    /// parameter but every reader takes, and as RFC 2231's `filename*` in the disposition, which the standard does
    /// give; both break over as many lines as the name needs.
    static func fileHeaders(type: String, disposition: String, filename: String) -> [String] {
        // A type that isn't `type/subtype` in plain tokens would break the header it is written into.
        let type =
            type.wholeMatch(of: /[A-Za-z0-9!#$&^_.+-]+\/[A-Za-z0-9!#$&^_.+-]+/) == nil
            ? "application/octet-stream" : type
        let filename = oneLine(filename)
        if readsAsWritten(filename), filename.count <= 60, !filename.contains(where: { $0 == "\"" || $0 == "\\" }) {
            return [
                "Content-Type: \(type);\r\n name=\"\(filename)\"",
                "Content-Disposition: \(disposition);\r\n filename=\"\(filename)\"",
            ]
        }
        return [
            "Content-Type: \(type);\r\n name=\"\(encodedWords(filename).joined(separator: "\r\n "))\"",
            "Content-Disposition: \(disposition);\r\n " + extendedParameter("filename", filename),
        ]
    }

    /// RFC 2231's `name*=UTF-8''…` for a value that isn't plain ASCII or is long, continued over several lines
    /// (`name*0*=UTF-8''…; name*1*=…`) when it is long.
    static func extendedParameter(_ name: String, _ value: String) -> String {
        let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".utf8)
        let digits = Array("0123456789ABCDEF".utf8)
        // Each byte is one piece, itself or its escape, so a line never ends inside an escape.
        var sections: [[UInt8]] = [[]]
        for byte in value.utf8 {
            let piece =
                unreserved.contains(byte)
                ? [byte] : [UInt8(ascii: "%"), digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]]
            if sections[sections.count - 1].count + piece.count > 50 { sections.append([]) }
            sections[sections.count - 1] += piece
        }
        let texts = sections.map { String(decoding: $0, as: UTF8.self) }
        guard texts.count > 1 else { return "\(name)*=UTF-8''\(texts[0])" }
        return texts.enumerated().map { index, text in "\(name)*\(index)*=\(index == 0 ? "UTF-8''" : "")\(text)" }
            .joined(separator: ";\r\n ")
    }

    /// A message's ID as a reply names the message it answers, or `nil` for one too long for any line, which a
    /// server would refuse the reply over: an ID can't be folded, and none made in good faith is that long.
    static func reference(_ id: String) -> String? {
        let id = oneLine(id).trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty, id.count <= 900 else { return nil }
        return id.hasPrefix("<") ? id : "<\(id)>"
    }

    /// `date` as RFC 5322 writes it, in `timeZone`: `Sat, 28 Nov 2026 21:36:08 -0600`.
    static func rfc5322Date(_ date: Date, in timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter.string(from: date)
    }
}
