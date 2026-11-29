import Foundation
import MailCore

nonisolated extension RichText {
    /// Where a link in a message may lead: a web page or an address, never a script a recipient's app could run.
    static let linkSchemes: Set<String> = ["http", "https", "mailto"]

    /// Reads back the HTML `html` writes, and the HTML other mail apps write for a draft, as far as the editor can
    /// hold it: its paragraphs, lists and quotes, and the styles, sizes, colors and links of its words. A tag it
    /// doesn't know is skipped and its text kept; style sheets, scripts and comments hold no words and are left out.
    init(html: String) {
        var reader = HTMLReader()
        // A tag, or a declaration, which holds no words (`<!DOCTYPE html>`, or the `<![if !supportLists]>` Outlook
        // writes in every list item), or words. A `<` that starts neither is one of the words.
        let pieces = /<(\/?)([a-zA-Z]\w*)([^<>]*)>|<[!?][^<>]*>|((?:[^<]|<(?![\/!?a-zA-Z]))+)/
        for match in HTMLEntities.shownMarkup(of: html).matches(of: pieces) {
            if let words = match.output.4 {
                reader.read(words: words)
            } else if let name = match.output.2 {
                reader.read(tag: name.lowercased(), isClosing: match.output.1 == "/", attributes: match.output.3 ?? "")
            }
        }
        self.init(reader.read)
    }
}

/// Builds paragraphs from HTML's tags and words, in the order they come.
nonisolated private struct HTMLReader {
    /// An element that holds paragraphs.
    enum Container {
        case quote, bulleted, numbered
    }

    /// Where the reader stands, which decides whether the next words carry on the last paragraph or start one.
    enum Place: Equatable {
        /// In a block that just opened and holds nothing yet. A block that opens here takes its place, as when one
        /// `div` wraps the whole message, and one that closes here was empty and leaves no line.
        case blockStart
        /// After words. `owed` is the space a line break in the source, or the end of a table's cell, stands for
        /// after them, in their format: words that follow in the same paragraph come after it, and it is nothing
        /// if the paragraph ends there.
        case inParagraph(owed: RichText.Run?)
        /// After a `<br>`: the next words start a paragraph. A block that closes here was only held open by it, as
        /// the empty line `<div><br></div>` is.
        case afterBreak
        /// After a block, list or quote opened or closed, or before anything: the next words start a paragraph.
        case betweenBlocks
    }

    private var paragraphs: [RichText.Paragraph] = []
    private var place = Place.betweenBlocks
    /// The quotes and lists open around the text, innermost last: each new paragraph is quoted as deeply as there
    /// are quotes, and is an item of the innermost list.
    private var containers: [Container] = []
    /// The direction each open block, list and quote states, innermost last; `nil` where it states none. A
    /// paragraph reads in the innermost one stated, so every line inside Gmail's one `<div dir="rtl">` does.
    private var directions: [RichText.Direction?] = []
    /// How many `pre` blocks are open. Inside one, the source's line breaks are the text's own.
    private var preformatted = 0
    private var styles: [RichText.Style: Int] = [:]
    private var links: [URL?] = []
    /// The size and color each open `span` or `font` sets, innermost last; `nil` where it sets none.
    private var spans: [(size: RichText.Size?, color: RichText.TextColor?)] = []

    /// The paragraphs read so far. A block still open that holds nothing, as the wrapper a quote was cut out of
    /// is, is no line.
    var read: [RichText.Paragraph] { place == .blockStart ? Array(paragraphs.dropLast()) : paragraphs }

    mutating func read(words source: Substring) {
        let source = source.replacing("\r\n", with: "\n").replacing("\r", with: "\n")
        guard preformatted == 0 else { return read(preformatted: source) }
        // A line break in the source is white space like any other, and none at all where a paragraph starts or
        // ends: other apps lay their HTML out on lines of its own. Spaces typed in a line are kept as they are.
        var words = source.replacing(/[ \t]*\n[ \t\n]*/, with: "\n")
        var owed: RichText.Run?
        if case .inParagraph(let space) = place {
            owed = space
            if words.first == "\n" {
                words.removeFirst()
                owed = owed ?? run(" ")
            }
        } else if words.first == "\n" {
            words.removeFirst()
        }
        if place == .betweenBlocks { words = words.drop { $0 == " " || $0 == "\t" } }
        let endsWithBreak = words.last == "\n"
        if endsWithBreak { words.removeLast() }
        guard !words.isEmpty else {
            if case .inParagraph = place { place = .inParagraph(owed: owed ?? (endsWithBreak ? run(" ") : nil)) }
            return
        }
        if let owed { paragraphs[paragraphs.count - 1].append(owed) }
        append(words.replacing("\n", with: " "))
        if endsWithBreak { place = .inParagraph(owed: run(" ")) }
    }

    /// Words inside a `pre`: each line of the source is a line, but for a break right after the tag, which HTML
    /// leaves out.
    private mutating func read(preformatted source: Substring) {
        var lines = source.split(separator: "\n", omittingEmptySubsequences: false)[...]
        if place == .blockStart, lines.count > 1, lines.first?.isEmpty == true { lines.removeFirst() }
        for (index, line) in lines.enumerated() {
            if index > 0 { breakLine() }
            if !line.isEmpty { append(line) }
        }
    }

    /// Adds words in the format the open tags give them, starting a paragraph where one is due.
    private mutating func append(_ words: Substring) {
        if place == .afterBreak || place == .betweenBlocks { startParagraph() }
        place = .inParagraph(owed: nil)
        // A line break written as a character reference is white space too.
        paragraphs[paragraphs.count - 1].append(
            run(HTMLEntities.decode(String(words)).replacing("\n", with: " ")))
    }

    /// `text` in the format the open tags give it.
    private func run(_ text: String) -> RichText.Run {
        RichText.Run(
            text: text, styles: Set(RichText.Style.allCases.filter { styles[$0, default: 0] > 0 }),
            link: links.last ?? nil, size: spans.compactMap(\.size).last ?? .normal,
            color: spans.compactMap(\.color).last ?? .automatic)
    }

    mutating func read(tag name: String, isClosing: Bool, attributes: Substring) {
        switch name {
        case "div", "li", "p", "h1", "h2", "h3", "h4", "h5", "h6", "tr", "pre", "center", "address", "dt", "dd":
            if name == "pre" { preformatted = max(0, preformatted + (isClosing ? -1 : 1)) }
            isClosing ? closeBlock() : openBlock(direction: Self.direction(in: attributes))
        case "br": breakLine()
        case "hr":
            // A rule stands between two lines.
            if place != .blockStart { place = .betweenBlocks }
        case "td", "th":
            // A table's cells stay apart on their row.
            if isClosing, case .inParagraph = place { place = .inParagraph(owed: run(" ")) }
        case "ul": toggle(.bulleted, isClosing: isClosing, direction: Self.direction(in: attributes))
        case "ol": toggle(.numbered, isClosing: isClosing, direction: Self.direction(in: attributes))
        case "blockquote": toggle(.quote, isClosing: isClosing, direction: Self.direction(in: attributes))
        case "span", "font":
            if isClosing {
                _ = spans.popLast()
            } else {
                let attributes = String(attributes)
                spans.append(
                    (RichText.Size(htmlAttributes: attributes), RichText.TextColor(htmlAttributes: attributes)))
            }
        case "a" where isClosing: _ = links.popLast()
        case "a":
            let href = attributes.firstMatch(of: /(?i)\shref\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))/)
                .flatMap { $0.1 ?? $0.2 ?? $0.3 }
            let url = href.flatMap { URL(string: HTMLEntities.decode(String($0))) }
            links.append(url.flatMap { RichText.linkSchemes.contains($0.scheme?.lowercased() ?? "") ? $0 : nil })
        default:
            guard let style = RichText.Style(tag: name) else { break }
            // A closing tag that nothing opened closes nothing.
            styles[style] = max(0, styles[style, default: 0] + (isClosing ? -1 : 1))
        }
    }

    private static func direction(in attributes: Substring) -> RichText.Direction? {
        attributes.firstMatch(of: /(?i)\sdir\s*=\s*["']?(\w+)/)
            .flatMap { RichText.Direction(rawValue: $0.1.lowercased()) }
    }

    private mutating func startParagraph() {
        let quoteLevel = RichText.QuoteLevel(rawValue: containers.count(where: { $0 == .quote }))
        let block =
            containers.last(where: { $0 != .quote }).map { $0 == .numbered ? RichText.Block.numbered : .bulleted }
            ?? .body
        paragraphs.append(
            RichText.Paragraph(
                block: block, quoteLevel: quoteLevel, direction: directions.compactMap(\.self).last ?? .auto))
    }

    private mutating func openBlock(direction: RichText.Direction?) {
        // A block inside one that holds nothing yet is the same paragraph.
        if place == .blockStart { paragraphs.removeLast() }
        directions.append(direction)
        startParagraph()
        place = .blockStart
    }

    private mutating func closeBlock() {
        if place == .blockStart { paragraphs.removeLast() }
        _ = directions.popLast()
        place = .betweenBlocks
    }

    private mutating func breakLine() {
        switch place {
        case .blockStart, .inParagraph:
            place = .afterBreak
        case .afterBreak, .betweenBlocks:
            // A second break in a row, or one between blocks, is an empty line.
            startParagraph()
        }
    }

    /// Opens a `container`, or closes the innermost one. Either way the next words start a paragraph, quoted and
    /// listed as the containers then say.
    private mutating func toggle(_ container: Container, isClosing: Bool, direction: RichText.Direction?) {
        if place == .blockStart { paragraphs.removeLast() }
        place = .betweenBlocks
        if isClosing {
            _ = containers.popLast()
            _ = directions.popLast()
        } else {
            containers.append(container)
            directions.append(direction)
        }
    }
}
