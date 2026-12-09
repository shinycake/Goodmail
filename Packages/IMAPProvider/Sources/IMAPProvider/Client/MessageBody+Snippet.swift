import MailCore

extension MessageBody {
    /// The start of the body's words, on one line and without preheader filler, as Gmail's snippets are.
    var snippet: String {
        String(SnippetText.oneLine(text).prefix(200))
    }
}

/// The start of a message's words, as far as the bytes fetched for it reach.
enum Snippet: Equatable, Sendable {
    case found(String)
    /// The bytes ended before the first word, as when a long style sheet at the top of an HTML mail fills them, or
    /// before the HTML part, when the plain part is that HTML with only its tags taken out.
    case pastFetchedBytes

    /// What the mailbox list shows.
    var text: String {
        switch self {
        case .found(let text): text
        case .pastFetchedBytes: ""
        }
    }
}
