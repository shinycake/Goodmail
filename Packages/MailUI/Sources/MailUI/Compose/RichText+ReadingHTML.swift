import Foundation
import MailCore

nonisolated extension RichText {
    /// Reads back the HTML `html` writes, and the HTML other mail apps write for a draft, as far as the editor can
    /// hold it: its paragraphs, lists and quotes, and the styles, sizes, colors and links of its words. A tag it
    /// doesn't know is skipped and its text kept; style sheets, scripts and comments hold no words and are left out.
    init(html: String) {
        var reader = HTMLReader()
        for match in HTMLEntities.shownMarkup(of: html).matches(of: /<(\/?)(\w+)([^>]*)>|([^<]+)/) {
            if let words = match.output.4 {
                reader.read(words: words)
            } else if let name = match.output.2 {
                reader.read(tag: name.lowercased(), isClosing: match.output.1 == "/", attributes: match.output.3 ?? "")
            }
        }
        self.init(reader.paragraphs)
    }
}

/// Builds paragraphs from HTML's tags and words, in the order they come.
nonisolated private struct HTMLReader {
    /// An element that holds paragraphs.
    enum Container {
        case quote, bulleted, numbered
    }

    /// Where the reader stands, which decides whether the next words carry on the last paragraph or start one.
    enum Place {
        /// In a block that just opened and holds nothing yet. A block that opens here takes its place, as when one
        /// `div` wraps the whole message, and one that closes here was empty and leaves no line.
        case blockStart
        /// After words.
        case inParagraph
        /// After a `<br>`: the next words start a paragraph. A block that closes here was only held open by it, as
        /// the empty line `<div><br></div>` is.
        case afterBreak
        /// After a block, list or quote opened or closed, or before anything: the next words start a paragraph.
        case betweenBlocks
    }

    private(set) var paragraphs: [RichText.Paragraph] = []
    private var place = Place.betweenBlocks
    /// The quotes and lists open around the text, innermost last: each new paragraph is quoted as deeply as there
    /// are quotes, and is an item of the innermost list.
    private var containers: [Container] = []
    private var styles: [RichText.Style: Int] = [:]
    private var links: [URL?] = []
    /// The size and color each open `span` or `font` sets, innermost last; `nil` where it sets none.
    private var sizes: [RichText.Size?] = []
    private var colors: [RichText.TextColor?] = []

    mutating func read(words source: Substring) {
        // A line break in the source is white space like any other, and none at all where a line starts: other
        // apps lay their HTML out on lines of its own. Spaces typed in a line are kept as they are.
        var words = source.replacing(/[ \t]*[\r\n][ \t\r\n]*/, with: "\n")
        if place != .inParagraph, words.first == "\n" { words.removeFirst() }
        if place == .betweenBlocks { words = words.drop { $0 == " " || $0 == "\t" } }
        guard !words.isEmpty else { return }
        if place == .afterBreak || place == .betweenBlocks { startParagraph() }
        place = .inParagraph
        paragraphs[paragraphs.count - 1].append(
            RichText.Run(
                text: HTMLEntities.decode(String(words.replacing("\n", with: " "))),
                styles: Set(RichText.Style.allCases.filter { styles[$0, default: 0] > 0 }), link: links.last ?? nil,
                size: sizes.compactMap(\.self).last ?? .normal,
                color: colors.compactMap(\.self).last ?? .automatic))
    }

    mutating func read(tag name: String, isClosing: Bool, attributes: Substring) {
        switch name {
        case "div", "li", "p", "h1", "h2", "h3", "h4", "h5", "h6", "tr":
            isClosing ? closeBlock() : openBlock(direction: Self.direction(in: attributes))
        case "br": breakLine()
        case "ul": toggle(.bulleted, isClosing: isClosing)
        case "ol": toggle(.numbered, isClosing: isClosing)
        case "blockquote": toggle(.quote, isClosing: isClosing)
        case "span", "font":
            if isClosing {
                _ = sizes.popLast()
                _ = colors.popLast()
            } else {
                sizes.append(RichText.Size(htmlAttributes: String(attributes)))
                colors.append(RichText.TextColor(htmlAttributes: String(attributes)))
            }
        case "a" where isClosing: _ = links.popLast()
        case "a":
            let href = attributes.firstMatch(of: /href\s*=\s*(?:"([^"]*)"|'([^']*)')/).flatMap { $0.1 ?? $0.2 }
            links.append(href.flatMap { URL(string: HTMLEntities.decode(String($0))) })
        default:
            guard let style = RichText.Style(tag: name) else { break }
            styles[style, default: 0] += isClosing ? -1 : 1
        }
    }

    private static func direction(in attributes: Substring) -> RichText.Direction? {
        attributes.firstMatch(of: /\bdir\s*=\s*["']?(\w+)/).flatMap { RichText.Direction(rawValue: $0.1.lowercased()) }
    }

    private mutating func startParagraph(direction: RichText.Direction = .auto) {
        let quoteLevel = RichText.QuoteLevel(rawValue: containers.count(where: { $0 == .quote }))
        let block =
            containers.last(where: { $0 != .quote }).map { $0 == .numbered ? RichText.Block.numbered : .bulleted }
            ?? .body
        paragraphs.append(RichText.Paragraph(block: block, quoteLevel: quoteLevel, direction: direction))
    }

    private mutating func openBlock(direction: RichText.Direction?) {
        // A block inside one that holds nothing yet is the same paragraph, in the direction either one states.
        let outer = place == .blockStart ? paragraphs.popLast()?.direction : nil
        startParagraph(direction: direction ?? outer ?? .auto)
        place = .blockStart
    }

    private mutating func closeBlock() {
        if place == .blockStart { paragraphs.removeLast() }
        place = .betweenBlocks
    }

    private mutating func breakLine() {
        switch place {
        case .blockStart, .inParagraph:
            place = .afterBreak
        case .afterBreak:
            // A second break in a row is an empty line.
            startParagraph()
        case .betweenBlocks:
            startParagraph()
        }
    }

    /// Opens a `container`, or closes the innermost one. Either way the next words start a paragraph, quoted and
    /// listed as the containers then say.
    private mutating func toggle(_ container: Container, isClosing: Bool) {
        if place == .blockStart { paragraphs.removeLast() }
        place = .betweenBlocks
        if isClosing { _ = containers.popLast() } else { containers.append(container) }
    }
}
