import MailCore
import UIKit

/// A row's preview line: the snippet, or for a long newsletter or conversation the gist Apple's model wrote, which
/// says so with Apple Intelligence's mark, as Apple asks of text a model wrote.
extension ThreadSummary {
    var preview: String { gist ?? snippet }

    /// What VoiceOver says of the preview, naming who wrote a gist.
    var spokenPreview: String {
        guard let gist else { return snippet }
        return String(
            localized: "Summarized by Apple Intelligence: \(gist)", table: "Mailbox", bundle: .module,
            comment: "VoiceOver: a list row's one-line summary that Apple's model wrote; the argument is the summary")
    }
}

extension UILabel {
    /// Shows `gist` in the label's font and color, led by Apple Intelligence's mark.
    func setGistText(_ gist: String) {
        let mark = UIImage(
            systemName: "apple.intelligence", withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small)
        )?
        .withTintColor(textColor, renderingMode: .alwaysOriginal)
        setContentText(gist, leading: mark)
    }
}
