import Foundation

/// A message's HTML as another message carries it: quoted below a reply or a forward, or taken apart again when a
/// draft that holds a quote is reopened.
enum QuotedHTML {
    /// `html` taken apart: its style sheets, and the rest. A sheet inside a comment stays where it is, since
    /// `<!--[if mso]>` holds the ones a newsletter means for Outlook alone, and a `<style>` that never closes is
    /// no sheet. Each stretch is read once, so a message made of thousands of unclosed tags costs no more than
    /// its length.
    static func takingStyleSheets(from html: String) -> (sheets: String, rest: String) {
        var sheets = ""
        var kept = ""
        var rest = html[...]
        while let open = rest.firstMatch(of: /(?i)<!--|<style(?=[\s>\/])/) {
            let inside = rest[open.range.upperBound...]
            if open.output.hasPrefix("<!") {
                guard let close = inside.range(of: "-->") else { break }
                kept += rest[..<close.upperBound]
                rest = rest[close.upperBound...]
            } else {
                guard let close = inside.firstMatch(of: /(?i)<\/style\s*>/) else { break }
                kept += rest[..<open.range.lowerBound]
                sheets += rest[open.range.lowerBound..<close.range.upperBound]
                rest = rest[close.range.upperBound...]
            }
        }
        return (sheets, kept + rest)
    }

    /// What's inside `<body>`, so a quoted document nests in ours, in a block that keeps what the document's own
    /// `<body>` and `<html>` tags said of it: its direction, so a Hebrew message still reads right to left, and
    /// its style and background. With `keepingStyleSheets`, the style sheets of its head come first, so a forwarded
    /// newsletter keeps its layout. A reply leaves every style sheet out, as Gmail does: they would restyle the
    /// answer too.
    static func content(of html: String, keepingStyleSheets: Bool) -> String {
        let withoutSheets = { (html: String) in keepingStyleSheets ? html : takingStyleSheets(from: html).rest }
        guard let page = Page(html) else { return withoutSheets(html) }
        let sheets = keepingStyleSheets ? page.styleSheets : ""
        let attributes = page.blockAttributes
        let content = withoutSheets(String(page.content))
        return sheets + (attributes.isEmpty ? content : "<div\(attributes)>\(content)</div>")
    }

    /// A saved message's HTML as the composer takes it: what was written, and the conversation quoted below it,
    /// which stays as it was sent rather than being read into the editor and written out again plainer. The quote
    /// starts where the app that wrote it marked it, and keeps the page's style sheets.
    static func split(_ html: String) -> (written: String, quote: String?) {
        let page = Page(html)
        let content = page?.content ?? html[...]
        guard let start = quoteStart(in: content) else { return (String(content), nil) }
        // The line break between the two is `MIMEWriter`'s, put back when the message is written again.
        let written = content[..<start].replacing(/(?i)<br\s*\/?>\s*$/, with: "")
        return (String(written), (page?.styleSheets ?? "") + content[start...])
    }

    /// Where a quote is marked to start, as Gmail and Goodmail, Yahoo, Proton and Thunderbird mark it by class,
    /// Apple Mail and Thunderbird by a cited `blockquote`, and Outlook by an ID.
    private static var quoteMark: Regex<(Substring, Substring?, Substring?, Substring?)> {
        /(?i)<(div|blockquote)\b[^<>]*\bclass\s*=\s*["'][^"'<>]*\b(gmail_quote|yahoo_quoted|protonmail_quote|moz-cite-prefix)|<(blockquote)\b[^<>]*\btype\s*=\s*["']?cite|<div\b[^<>]*\bid\s*=\s*["']?(?:appendonsend|divRplyFwdMsg)\b/
    }

    /// Where the conversation quoted at the end of `content` starts. `nil` when nothing is quoted, and when the
    /// writer wrote on below the quote or between its lines, as a Thunderbird reply under the quote, an answer
    /// given point by point and a signature below it all are: those words are the writer's to edit, so the whole
    /// message is.
    private static func quoteStart(in content: Substring) -> String.Index? {
        guard let mark = content.firstMatch(of: quoteMark) else { return nil }
        let start = mark.range.lowerBound
        let end: String.Index
        if let cited = mark.output.3 {
            end = self.end(ofElement: cited, openingAt: start, in: content)
        } else if let name = mark.output.1, let kind = mark.output.2 {
            let elementEnd = self.end(ofElement: name, openingAt: start, in: content)
            // Thunderbird's mark is the "On … wrote:" line; what it quotes is the `blockquote` after it.
            if kind.lowercased() == "moz-cite-prefix",
                let quoted = content[elementEnd...].firstMatch(of: /(?i)<blockquote\b/)
            {
                end = self.end(ofElement: "blockquote", openingAt: quoted.range.lowerBound, in: content)
            } else {
                end = elementEnd
            }
        } else {
            // Outlook marks only where the quote starts; it runs to the end.
            end = content.endIndex
        }
        let after = content[end...]
        let isWrittenOn =
            after.contains(/(?i)<img\b/)
            || !HTMLEntities.plainText(fromHTML: String(after)).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return isWrittenOn ? nil : start
    }

    /// Where the `div` or `blockquote` whose tag opens at `start` closes, counting the ones nested in it; the end
    /// of `content` when it never does.
    private static func end(ofElement name: some StringProtocol, openingAt start: String.Index, in content: Substring)
        -> String.Index
    {
        var depth = 0
        for tag in content[start...].matches(of: /(?i)<(\/?)(div|blockquote)\b[^<>]*>/)
        where tag.output.2.caseInsensitiveCompare(name) == .orderedSame {
            depth += tag.output.1.isEmpty ? 1 : -1
            if depth <= 0 { return tag.range.upperBound }
        }
        return content.endIndex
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
            guard let open = html.firstMatch(of: /(?i)<body\b([^<>]*)>/) else { return nil }
            let rest = html[open.range.upperBound...]
            let close = rest.range(of: "</body>", options: [.caseInsensitive, .backwards])
            head = html[..<open.range.lowerBound]
            bodyAttributes = open.output.1
            content = rest[..<(close?.lowerBound ?? rest.endIndex)]
        }

        var styleSheets: String { QuotedHTML.takingStyleSheets(from: String(head)).sheets }

        /// The attributes of a block that stands in for the page's `<body>`, each with its leading space.
        var blockAttributes: String {
            let htmlAttributes = head.firstMatch(of: /(?i)<html\b([^<>]*)>/)?.output.1 ?? ""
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
