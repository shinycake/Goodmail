/// An RFC 5322 quoted string, as a display name or a parameter is written when it holds more than plain words:
/// `"Levi, Dana"`. A backslash makes the character after it text.
enum QuotedString {
    /// The quote that closes the one `text` starts with, or `nil` when none does.
    static func closingQuote(in text: Substring) -> Substring.Index? {
        var index = text.index(after: text.startIndex)
        while index < text.endIndex {
            switch text[index] {
            case "\"": return index
            case "\\": index = text.index(index, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex
            default: index = text.index(after: index)
            }
        }
        return nil
    }

    /// What is between the quotes, as the text it stands for.
    static func unescaped(_ content: Substring) -> String {
        var text = ""
        var escaped = false
        for character in content {
            if character == "\\", !escaped {
                escaped = true
            } else {
                text.append(character)
                escaped = false
            }
        }
        return text
    }

    /// `text` between quotes, with the quotes and backslashes in it escaped.
    static func quoted(_ text: String) -> String {
        "\"\(text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\""))\""
    }
}
