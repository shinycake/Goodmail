/// Plain text sent as `format=flowed` (RFC 3676): its sender wrapped each paragraph into short lines for old
/// screens and left a space at the end of every line that goes on, so a reader can put the paragraph back together
/// and wrap it to its own width.
enum FlowedText {
    /// `text` with each paragraph on one line. `deletingSpaces` is the `delsp=yes` parameter: the space that marks
    /// a line as going on is then not part of the words, as in text without spaces between words.
    static func unflowed(_ text: String, deletingSpaces: Bool) -> String {
        /// `goesOn` is whether the paragraph's last line said it goes on.
        var paragraphs: [(depth: Int, words: String, goesOn: Bool)] = []
        for line in text.textLines {
            let depth = line.prefix { $0 == ">" }.count
            var words = line.dropFirst(depth)
            // A line that would start with a space, `>` or "From " was sent with a space before it.
            if words.first == " " { words = words.dropFirst() }
            // The signature separator ends in a space and never goes on.
            let flows = words.hasSuffix(" ") && words != "-- "
            if flows, deletingSpaces { words = words.dropLast() }
            // A paragraph never runs from one quote depth into another, nor past an empty line.
            if !words.isEmpty, words != "-- ", let last = paragraphs.indices.last, paragraphs[last].goesOn,
                paragraphs[last].depth == depth
            {
                paragraphs[last].words += words
                paragraphs[last].goesOn = flows
            } else {
                paragraphs.append((depth, String(words), flows))
            }
        }
        return paragraphs.map { paragraph in
            let quote = String(repeating: ">", count: paragraph.depth)
            return paragraph.depth > 0 && !paragraph.words.isEmpty
                ? "\(quote) \(paragraph.words)" : quote + paragraph.words
        }.joined(separator: "\n")
    }
}
