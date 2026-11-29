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
private enum MailboxText {
    /// No angle brackets yet. The words may turn out to be a display name, or be the address itself: `written` is
    /// the mailbox as written, without its comments.
    case words([String], written: String)
    /// The angle brackets gave the address, and the words before them are the name. Words after them are no part
    /// of either.
    case addressed(name: [String], address: String)

    static let empty = MailboxText.words([], written: "")

    mutating func add(word: String, written text: Substring) {
        guard case .words(let words, let written) = self else { return }
        self = .words(words + [word], written: written + text)
    }

    /// Takes `address`, what a pair of angle brackets holds, unless an earlier pair already gave one.
    mutating func add(address: String) -> Bool {
        guard case .words(let words, _) = self else { return false }
        self = .addressed(name: words, address: address)
        return true
    }

    /// `nil` for a mailbox with nothing in it, as after a list's last comma. Text without angle brackets is an
    /// address whatever it holds, so what a writer has typed so far can be shown and checked. Where there is no
    /// name, a comment gives it, as in the old form `a@b.c (Name)`.
    func contact(comments: [String]) -> Contact? {
        let comment = comments.first { !$0.isEmpty }
        switch self {
        case .addressed(let words, let address):
            let name = words.filter { !$0.isEmpty }.joined(separator: " ")
            return Contact(name: name.isEmpty ? comment : name, address: address)
        case .words(_, let written):
            let address = written.trimmingCharacters(in: .whitespaces)
            return address.isEmpty ? nil : Contact(name: comment, address: address)
        }
    }
}

/// Reads an address list (RFC 5322 §3.4) leniently: what doesn't close, a quote, a comment or an angle bracket, is
/// read as text.
private struct MailboxList {
    private(set) var contacts: [Contact] = []
    private var mailbox = MailboxText.empty
    private var comments: [String] = []

    /// With `splitting` off the text is one mailbox, and its commas and semicolons are text.
    init(_ text: String, splitting: Bool) {
        // Only a list that closes a group with a semicolon opens one with a colon; elsewhere a colon is text.
        let hasGroups = splitting && text.contains(";")
        var marks = AddressMarks(text)
        var rest = text[...]
        while let first = rest.first {
            let afterFirst = rest.index(after: rest.startIndex)
            if first == "\"", let close = marks.closingQuote(in: rest) {
                mailbox.add(word: QuotedString.unescaped(rest[afterFirst..<close]), written: rest[...close])
                rest = rest[rest.index(after: close)...]
            } else if first == "\"" {
                // A quote that never closes quotes nothing.
                rest = rest[afterFirst...]
            } else if first == "(", let close = marks.closingParenthesis(in: rest) {
                comments.append(QuotedString.unescaped(rest[afterFirst..<close]).trimmingCharacters(in: .whitespaces))
                rest = rest[rest.index(after: close)...]
            } else if first == "<", let close = marks.closingAngle(in: rest),
                mailbox.add(address: rest[afterFirst..<close].trimmingCharacters(in: .whitespaces))
            {
                rest = rest[rest.index(after: close)...]
            } else if splitting, first == "," || first == ";" {
                endMailbox()
                rest = rest[afterFirst...]
            } else if first.isWhitespace {
                mailbox.add(word: "", written: rest[..<afterFirst])
                rest = rest[afterFirst...]
            } else {
                // A word runs to the next mark. Its first character is text even when it is a mark that didn't close.
                let end = rest[afterFirst...].firstIndex { Self.endsWord($0, splitting: splitting) } ?? rest.endIndex
                var word = rest[..<end]
                // A colon inside square brackets is an address literal's, as in `user@[IPv6:2001:db8::1]`.
                if hasGroups, let colon = word.firstIndex(of: ":"), !word[..<colon].contains("[") {
                    // The words up to here name the group, and are no one's name.
                    mailbox = .empty
                    comments = []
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
        if let contact = mailbox.contact(comments: comments) { contacts.append(contact) }
        mailbox = .empty
        comments = []
    }
}

/// Where the quotes, comments and angle brackets of an address header close. A mark that doesn't close is looked
/// for once: after the first quote or angle bracket found open to the end, no later one can close either, and the
/// comments are paired in one pass. So a header made of thousands of open marks is read once, not once per mark.
struct AddressMarks {
    /// Each comment's opening parenthesis and the one that closes it; comments nest.
    private let commentEnds: [String.Index: String.Index]
    private var quotesClose = true
    private var anglesClose = true

    init(_ text: String) {
        var ends: [String.Index: String.Index] = [:]
        var open: [String.Index] = []
        var index = text.startIndex
        while index < text.endIndex {
            switch text[index] {
            case "\\":
                // A backslash takes the next character as text.
                index = text.index(index, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex
                continue
            case "(": open.append(index)
            case ")": if let opened = open.popLast() { ends[opened] = index }
            default: break
            }
            index = text.index(after: index)
        }
        commentEnds = ends
    }

    /// The parenthesis that closes the comment `text` starts with.
    func closingParenthesis(in text: Substring) -> Substring.Index? {
        commentEnds[text.startIndex]
    }

    /// The quote that closes the quoted string `text` starts with.
    mutating func closingQuote(in text: Substring) -> Substring.Index? {
        guard quotesClose else { return nil }
        let close = QuotedString.closingQuote(in: text)
        quotesClose = close != nil
        return close
    }

    /// The bracket that closes the address `text` starts with. One inside quotes, as in `<"a>b"@example.com>`, is
    /// part of the address.
    mutating func closingAngle(in text: Substring) -> Substring.Index? {
        guard anglesClose else { return nil }
        var rest = text.dropFirst()
        while let first = rest.first {
            if first == ">" { return rest.startIndex }
            if first == "\"", let close = closingQuote(in: rest) {
                rest = rest[rest.index(after: close)...]
            } else {
                rest = rest.dropFirst()
            }
        }
        anglesClose = false
        return nil
    }
}
