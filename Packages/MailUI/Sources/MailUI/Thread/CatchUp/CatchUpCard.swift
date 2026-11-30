import MailCore
import UIKit

/// The quiet card above the first message that came since the reader last read a long conversation: what they said,
/// from Apple's model and marked with its symbol, or who wrote them. The reader can close it.
final class CatchUpCard: UIView {
    /// Asked when the reader closes the card.
    var onDismiss: (() -> Void)?

    private let symbol = UIImageView()
    private let title = UILabel()
    private let body = UIStackView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let close = ConfiguredButton(configuration: .plain())
    private var shown: CatchUp = .hidden

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "catch-up"
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 8)

        symbol.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .footnote)
        symbol.tintColor = .secondaryLabel
        symbol.setContentHuggingPriority(.required, for: .horizontal)
        title.font = .preferredFont(forTextStyle: .footnote).withWeight(.semibold)
        title.textColor = .secondaryLabel
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 0
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "xmark")
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .footnote)
        configuration.baseForegroundColor = .secondaryLabel
        close.configuration = configuration
        close.accessibilityLabel = String(
            localized: "Close", table: "CatchUp", bundle: .module, comment: "VoiceOver: closes the catch-up card")
        close.accessibilityIdentifier = "catch-up-close"
        close.setContentHuggingPriority(.required, for: .horizontal)
        close.addAction(UIAction { [weak self] _ in self?.onDismiss?() }, for: .primaryActionTriggered)

        let header = UIStackView(arrangedSubviews: [symbol, title, close])
        header.spacing = 6
        header.alignment = .center
        body.axis = .vertical
        body.spacing = 6
        body.alignment = .leading
        let stack = UIStackView(arrangedSubviews: [header, body])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: layoutMarginsGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: layoutMarginsGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: layoutMarginsGuide.trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Programmatic UI only") }

    func configure(_ catchUp: CatchUp) {
        guard catchUp != shown else { return }
        let wasReading = shown.isReading
        shown = catchUp
        for view in body.arrangedSubviews { view.removeFromSuperview() }
        spinner.stopAnimating()
        switch catchUp {
        case .hidden:
            break
        case .reading(let new):
            symbol.image = UIImage(systemName: "apple.intelligence")
            title.text = CatchUpText.reading(new.count)
            spinner.startAnimating()
            body.addArrangedSubview(spinner)
        case .summarized(let new, let points):
            symbol.image = UIImage(systemName: "apple.intelligence")
            title.text = CatchUpText.since(new.count)
            for point in points { body.addArrangedSubview(line(for: point)) }
        case .counted(let new):
            symbol.image = UIImage(systemName: "envelope.badge")
            title.text = CatchUpText.since(new.count)
            body.addArrangedSubview(label(CatchUpText.senders(new.senders)))
        }
        setNeedsLayout()
        // The points take the spinner's place: VoiceOver reads them out.
        if wasReading, !catchUp.isReading {
            SystemAccessibility.post(.layoutChanged, argument: body.arrangedSubviews.first)
        }
    }

    /// "Dana: moved the review to Tuesday", the name in semibold, laid out in the direction of what was said, with
    /// the name isolated so a Latin name in a Hebrew point keeps its place.
    private func line(for point: CatchUp.Point) -> UILabel {
        let label = label("")
        label.setContentText(point.said)
        guard let said = label.attributedText, said.length > 0 else { return label }
        let line = NSMutableAttributedString(attributedString: said)
        let name = NSMutableAttributedString(
            attributedString: said.attributedSubstring(from: NSRange(location: 0, length: 1)))
        name.mutableString.setString("\u{2068}\(point.who)\u{2069}: ")
        name.addAttribute(
            .font, value: label.font.withWeight(.semibold), range: NSRange(location: 0, length: name.length))
        line.insert(name, at: 0)
        label.attributedText = line
        label.accessibilityLabel = CatchUpText.spoken(point)
        return label
    }

    private func label(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textColor = .label
        return label
    }
}

extension CatchUp {
    fileprivate var isReading: Bool {
        if case .reading = self { true } else { false }
    }
}

/// The card's words.
enum CatchUpText {
    static func reading(_ count: Int) -> String {
        String(
            localized: "Catching up on \(count) messages…", table: "CatchUp", bundle: .module,
            comment: "Catch-up card while Apple Intelligence reads the new messages; the argument is how many")
    }

    static func since(_ count: Int) -> String {
        String(
            localized: "\(count) new since you last read", table: "CatchUp", bundle: .module,
            comment: "Catch-up card's title; the argument is how many messages came since the reader last read")
    }

    static func senders(_ senders: [String]) -> String {
        String(
            localized: "From \(senders.formatted(.list(type: .and)))", table: "CatchUp", bundle: .module,
            comment: "Catch-up card without a summary: who wrote the new messages, as 'From Dana and Avi'")
    }

    static func spoken(_ point: CatchUp.Point) -> String {
        String(
            localized: "Summarized by Apple Intelligence: \(point.who): \(point.said)", table: "CatchUp",
            bundle: .module,
            comment: "VoiceOver: one point of the catch-up card that Apple's model wrote; who said it, then what")
    }
}
