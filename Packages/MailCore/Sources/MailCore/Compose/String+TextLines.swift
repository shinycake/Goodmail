extension String {
    /// The text's lines, however they end. Mail off the wire ends them with CRLF, which Swift reads as one character,
    /// never a "\n", so splitting on "\n" alone leaves its lines joined.
    var textLines: [Substring] {
        split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    }
}

extension Unicode.Scalar {
    /// A control character, or a line or paragraph separator: what can stand in neither a header nor a file name.
    /// `CharacterSet.controlCharacters` also holds the format characters, which belong to the text: the joiner
    /// inside a family emoji, Persian's zero-width non-joiner, and the marks that set a Hebrew line's direction.
    var isControl: Bool {
        switch properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator: true
        default: false
        }
    }
}
