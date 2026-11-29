import Foundation

extension Contact {
    /// Parses one RFC 5322 mailbox as providers return it, already MIME-decoded: `"Name" <a@b.c>`, `Name <a@b.c>`,
    /// `a@b.c` or `a@b.c (Name)`. A comma outside quotes is part of the name, since there is only one mailbox.
    public init(parsing header: String) {
        self = MailboxList(header, splitting: false).contacts.first ?? Contact(name: nil, address: "")
    }

    /// Parses an address list such as `To:`. Commas inside quotes, comments or angle brackets don't split it, a
    /// semicolon splits it as a comma does, and a group (`Team: a@b.c, d@e.f;`) gives its members, so
    /// `undisclosed-recipients:;` gives no one.
    public static func list(parsing header: String) -> [Contact] {
        MailboxList(header, splitting: true).contacts
    }
}

/// One mailbox of an address list while it is read.
private struct MailboxText {
    /// The display name's words, quoted or not: the ones before the address in angle brackets.
    var words: [String] = []
    /// The mailbox as written, without its comments: the address itself when no angle brackets hold one.
    var written = ""
    /// What the angle brackets hold.
    var angled: String?
    var comments: [String] = []

    mutating func add(word: String, written: Substring) {
        if angled == nil { words.append(word) }
        self.written += written
    }

    /// `nil` for a mailbox with nothing in it, as after a list's last comma. Text without angle brackets is an
    /// address whatever it holds, so what a writer has typed so far can be shown and checked. Where there is no
    /// name, a comment gives it, as in the old form `a@b.c (Name)`.
    var contact: Contact? {
        let comment = comments.first { !$0.isEmpty }
        if let angled {
            let name = words.joined(separator: " ")
            return Contact(name: name.isEmpty ? comment : name, address: angled)
        }
        let address = written.trimmingCharacters(in: .whitespaces)
        return address.isEmpty ? nil : Contact(name: comment, address: address)
    }
}

/// Reads an address list (RFC 5322 §3.4) leniently: what doesn't close, a quote, a comment or an angle bracket, is
/// read as text.
private struct MailboxList {
    private(set) var contacts: [Contact] = []
    private var mailbox = MailboxText()

    /// With `splitting` off the text is one mailbox, and its commas and semicolons are text.
    init(_ text: String, splitting: Bool) {
        // Only a list that closes a group with a semicolon opens one with a colon; elsewhere a colon is text.
        let hasGroups = splitting && text.contains(";")
        var rest = text[...]
        while let first = rest.first {
            let afterFirst = rest.index(after: rest.startIndex)
            if first == "\"", let close = QuotedString.closingQuote(in: rest) {
                mailbox.add(word: QuotedString.unescaped(rest[afterFirst..<close]), written: rest[...close])
                rest = rest[rest.index(after: close)...]
            } else if first == "\"" {
                // A quote that never closes quotes nothing.
                rest = rest[afterFirst...]
            } else if first == "(", let close = Self.closingParenthesis(in: rest) {
                mailbox.comments.append(
                    QuotedString.unescaped(rest[afterFirst..<close]).trimmingCharacters(in: .whitespaces))
                rest = rest[rest.index(after: close)...]
            } else if first == "<", mailbox.angled == nil, let close = Self.closingAngle(in: rest) {
                mailbox.angled = rest[afterFirst..<close].trimmingCharacters(in: .whitespaces)
                rest = rest[rest.index(after: close)...]
            } else if splitting, first == "," || first == ";" {
                endMailbox()
                rest = rest[afterFirst...]
            } else if first.isWhitespace {
                mailbox.written.append(first)
                rest = rest[afterFirst...]
            } else {
                // A word runs to the next mark. Its first character is text even when it is a mark that didn't close.
                let end = rest[afterFirst...].firstIndex { Self.endsWord($0, splitting: splitting) } ?? rest.endIndex
                var word = rest[..<end]
                if hasGroups, let colon = word.firstIndex(of: ":") {
                    // The words up to here name the group, and are no one's name.
                    mailbox = MailboxText()
                    word = word[word.index(after: colon)...]
                }
                if !word.isEmpty { mailbox.add(word: String(word), written: word) }
                rest = rest[end...]
            }
        }
        endMailbox()
    }

    private static func endsWord(_ character: Character, splitting: Bool) -> Bool {
        character.isWhitespace || "\"(<".contains(character) || (splitting && ",;".contains(character))
    }

    private mutating func endMailbox() {
        if let contact = mailbox.contact { contacts.append(contact) }
        mailbox = MailboxText()
    }

    /// The parenthesis that closes the comment `text` starts with; comments nest.
    private static func closingParenthesis(in text: Substring) -> Substring.Index? {
        var depth = 0
        var index = text.startIndex
        while index < text.endIndex {
            switch text[index] {
            case "\\": index = text.index(index, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex
            case "(":
                depth += 1
                index = text.index(after: index)
            case ")":
                depth -= 1
                if depth == 0 { return index }
                index = text.index(after: index)
            default: index = text.index(after: index)
            }
        }
        return nil
    }

    /// The bracket that closes the address `text` starts with. One inside quotes, as in `<"a>b"@example.com>`, is
    /// part of the address.
    private static func closingAngle(in text: Substring) -> Substring.Index? {
        var rest = text.dropFirst()
        while let first = rest.first {
            if first == ">" { return rest.startIndex }
            if first == "\"", let close = QuotedString.closingQuote(in: rest) {
                rest = rest[rest.index(after: close)...]
            } else {
                rest = rest.dropFirst()
            }
        }
        return nil
    }
}
