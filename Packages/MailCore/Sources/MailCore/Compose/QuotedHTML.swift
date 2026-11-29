import Foundation

/// A message's HTML as another message carries it: quoted below a reply or a forward, or taken apart again when a
/// draft that holds a quote is reopened.
enum QuotedHTML {
    /// A whole `<style>` element.
    static var styleSheet: Regex<Substring> { /(?is)<style\b[^>]*>.*?<\/style\s*>/ }

    /// What's inside `<body>`, so a quoted document nests in ours, in a block that keeps what the document's own
    /// `<body>` and `<html>` tags said of it: its direction, so a Hebrew message still reads right to left, and
    /// its style and background. With `keepingStyleSheets`, the style sheets of its head come first, so a forwarded
    /// newsletter keeps its layout. A reply leaves them out, as Gmail does: they would restyle the answer too.
    /// A fragment comes back as it is.
    static func content(of html: String, keepingStyleSheets: Bool) -> String {
        guard let page = Page(html) else { return html }
        let sheets = keepingStyleSheets ? page.styleSheets : ""
        let attributes = page.blockAttributes
        return sheets + (attributes.isEmpty ? String(page.content) : "<div\(attributes)>\(page.content)</div>")
    }

    /// A saved message's HTML as the composer takes it: what was written, and the conversation quoted below it,
    /// which stays as it was sent rather than being read into the editor and written out again plainer. The quote
    /// starts where the app that wrote it marked it, and keeps the page's style sheets.
    static func split(_ html: String) -> (written: String, quote: String?) {
        let page = Page(html)
        let content = page?.content ?? html[...]
        guard let quote = content.firstMatch(of: quoteStart) else { return (String(content), nil) }
        // The line break between the two is `MIMEWriter`'s, put back when the message is written again.
        let written = content[..<quote.range.lowerBound].replacing(/(?i)<br\s*\/?>\s*$/, with: "")
        return (String(written), (page?.styleSheets ?? "") + content[quote.range.lowerBound...])
    }

    /// Where a quote starts, as Gmail and Goodmail, Apple Mail and Thunderbird, Outlook, Yahoo and Proton mark it.
    private static var quoteStart: Regex<Substring> {
        /(?i)<(?:div|blockquote)\b[^>]*\bclass\s*=\s*["'][^"']*\b(?:gmail_quote|yahoo_quoted|protonmail_quote|moz-cite-prefix)|<blockquote\b[^>]*\btype\s*=\s*["']?cite|<div\b[^>]*\bid\s*=\s*["']?(?:appendonsend|divRplyFwdMsg)\b/
    }

    /// A whole HTML page, taken apart at its `<body>` tag.
    private struct Page {
        /// Everything before `<body>`: the `<html>` tag and the head.
        let head: Substring
        /// The attributes written in the `<body>` tag.
        let bodyAttributes: Substring
        let content: Substring

        /// `nil` for a fragment, which has no `<body>`.
        init?(_ html: String) {
            guard let open = html.firstMatch(of: /(?is)<body\b([^>]*)>/) else { return nil }
            let rest = html[open.range.upperBound...]
            let close = rest.range(of: "</body>", options: [.caseInsensitive, .backwards])
            head = html[..<open.range.lowerBound]
            bodyAttributes = open.output.1
            content = rest[..<(close?.lowerBound ?? rest.endIndex)]
        }

        var styleSheets: String { head.matches(of: QuotedHTML.styleSheet).map(\.output).joined() }

        /// The attributes of a block that stands in for the page's `<body>`, each with its leading space.
        var blockAttributes: String {
            let htmlAttributes = head.firstMatch(of: /(?is)<html\b([^>]*)>/)?.output.1 ?? ""
            let direction = [bodyAttributes, htmlAttributes].lazy
                .compactMap { $0.firstMatch(of: /(?i)\bdir\s*=\s*["']?(rtl|ltr|auto)\b/)?.output.1.lowercased() }.first
            let background = bodyAttributes.firstMatch(of: /(?i)\bbgcolor\s*=\s*["']?([#\w]+)/).map {
                "background-color:\($0.output.1)"
            }
            let style = bodyAttributes.firstMatch(of: /(?is)\bstyle\s*=\s*(?:"([^"]*)"|'([^']*)')/).flatMap {
                $0.output.1 ?? $0.output.2
            }
            // The page's own style comes last, so where it sets a background too, that one wins, as on the page.
            let styles = [background, style.map { String($0.replacing("\"", with: "&quot;")) }].compactMap(\.self)
            return (direction.map { " dir=\"\($0)\"" } ?? "")
                + (styles.isEmpty ? "" : " style=\"\(styles.joined(separator: ";"))\"")
        }
    }
}
