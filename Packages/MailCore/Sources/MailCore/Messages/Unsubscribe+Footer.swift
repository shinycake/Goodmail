import Foundation

extension Unsubscribe {
    /// How to leave the list `mime` came from: its `List-Unsubscribe` headers, else its footer's link when the
    /// message was sent in bulk and starts its thread. A personal message that forwards or quotes a list's mail
    /// carries that list's footer but neither of those marks, so it offers nothing.
    static func of(_ mime: MIMEPart, html: String?, sender: String, startsThread: Bool) -> Unsubscribe? {
        if let header = mime.header("List-Unsubscribe"),
            let unsubscribe = Unsubscribe(listUnsubscribe: header, post: mime.header("List-Unsubscribe-Post"))
        {
            return unsubscribe
        }
        guard startsThread, isBulk(mime), let html else { return nil }
        return Unsubscribe(footerOf: html, sender: sender)
    }

    /// The page a list's own "Unsubscribe" link opens, for a list that sends no `List-Unsubscribe` header and only
    /// puts the link in its footer, as mail sent straight through a service like Amazon SES often does. `nil` unless
    /// the HTML has a link of a few words that say unsubscribe, to a web page on the `sender` address's own site.
    /// The last such link wins, since the footer comes last.
    init?(footerOf html: String, sender: String) {
        guard Self.mayNameALink(html), let site = sender.split(separator: "@").last.map(Self.site(of:)) else {
            return nil
        }
        let page = Self.links(in: HTMLEntities.shownMarkup(of: html)).last { link in
            Self.saysUnsubscribe(link.words)
                && ["https", "http"].contains(link.url.scheme?.lowercased())
                && link.url.user() == nil && link.url.password() == nil
                && link.url.host().map(Self.site(of:)) == site
        }
        guard let page else { return nil }
        self = .page(page.url)
    }

    /// Headers that only mail sent in bulk carries: a list's own, or the marks a sending service adds.
    private static func isBulk(_ mime: MIMEPart) -> Bool {
        let marks = ["List-Id", "Feedback-ID", "X-SES-Outgoing", "X-SG-EID", "X-Mailgun-Sid", "X-PM-Message-Id"]
        let precedence = mime.header("Precedence")?.trimmingCharacters(in: .whitespaces).lowercased()
        return marks.contains { mime.header($0) != nil } || ["bulk", "list", "junk"].contains(precedence)
    }

    /// A link's address and the words it shows.
    private struct Link {
        let url: URL
        let words: String
    }

    /// The most markup a link's words are read from: a footer's link holds a few words, and reading a longer one
    /// would make a message of nested or unclosed links cost the square of its length.
    private static let longestLink = 2_000

    /// Each `<a href>` that closes, in order. Each stretch is read once: once a link never closes, none after it does
    /// either, so a message of thousands of unclosed links costs no more than its length.
    private static func links(in html: String) -> [Link] {
        var links: [Link] = []
        var rest = html[...]
        while let open = rest.firstMatch(of: /(?i)<a(?=[\s>\/])[^<>]*>/),
            let close = rest[open.range.upperBound...].firstRange(of: /(?i)<\/a\s*>/)
        {
            let inside = rest[open.range.upperBound..<close.lowerBound]
            if inside.utf8.count <= longestLink,
                let href = open.output.firstMatch(of: /(?i)\shref\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'<>]+))/),
                let address = href.output.1 ?? href.output.2 ?? href.output.3,
                let url = URL(string: HTMLEntities.decode(String(address)).trimmingCharacters(in: .whitespaces))
            {
                links.append(Link(url: url, words: HTMLEntities.plainText(fromHTML: String(inside))))
            }
            rest = rest[close.upperBound...]
        }
        return links
    }

    /// A quick look that skips the reading for mail whose HTML has none of the words `saysUnsubscribe` looks for.
    private static func mayNameALink(_ html: String) -> Bool {
        ["unsubscribe", "opt out", "opt-out", "הסר"].contains { html.range(of: $0, options: .caseInsensitive) != nil }
    }

    /// A few words that ask to leave: a link that says more is part of the message, not its footer.
    private static func saysUnsubscribe(_ words: String) -> Bool {
        let tokens = words.lowercased().split { !$0.isLetter }
        guard tokens.count <= 8 else { return false }
        return tokens.contains { ["unsubscribe", "הסרה", "להסרה", "הסר", "הסירו"].contains($0) }
            || zip(tokens, tokens.dropFirst()).contains { $0 == "opt" && $1 == "out" }
    }

    /// The registered domain a host belongs to: its last two labels, or three under a country's own second level,
    /// as `example.co.uk`. Close enough to tell a sender's site from another's without a public suffix list.
    private static func site(of host: some StringProtocol) -> String {
        let labels = host.lowercased().split(separator: ".")
        let underCountry =
            labels.count >= 3 && labels[labels.count - 1].count == 2
            && ["co", "com", "org", "net", "ac", "gov", "edu", "ltd", "plc"].contains(labels[labels.count - 2])
        return labels.suffix(underCountry ? 3 : 2).joined(separator: ".")
    }
}
