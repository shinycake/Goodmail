import MailCore
import UIKit

/// A row of small buttons under a conversation's subject, one for each thing it lets the reader do in a tap: follow a
/// package, check in, add a booking to the calendar, find the place. It scrolls sideways when they don't fit, and
/// stacks them at accessibility sizes, where one alone may fill the width.
final class ActionChipsRow: UIView {
    /// Asked with the chip the reader tapped.
    var onTap: ((ActionChip) -> Void)?

    private let scroller = UIScrollView()
    private let row = UIStackView()
    private var shown: [ActionChip] = []
    private var tint: UIColor?

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "action-chips"
        scroller.showsHorizontalScrollIndicator = false
        scroller.alwaysBounceHorizontal = false
        scroller.clipsToBounds = false
        scroller.translatesAutoresizingMaskIntoConstraints = false
        row.spacing = 8
        row.alignment = .leading
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroller)
        scroller.addSubview(row)
        NSLayoutConstraint.activate([
            scroller.topAnchor.constraint(equalTo: topAnchor),
            scroller.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroller.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroller.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: scroller.contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: scroller.contentLayoutGuide.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: scroller.contentLayoutGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: scroller.contentLayoutGuide.trailingAnchor),
            // The row sets the height; it never scrolls up and down.
            row.heightAnchor.constraint(equalTo: scroller.frameLayoutGuide.heightAnchor),
            // At least as wide as the view, so a stacked row fills it.
            row.widthAnchor.constraint(greaterThanOrEqualTo: scroller.frameLayoutGuide.widthAnchor),
        ])
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in self.stackForSize() }
        stackForSize()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Programmatic UI only") }

    func configure(_ chips: [ActionChip], tint: UIColor) {
        guard chips != shown || tint != self.tint else { return }
        shown = chips
        self.tint = tint
        for view in row.arrangedSubviews { view.removeFromSuperview() }
        for chip in chips { row.addArrangedSubview(button(for: chip, tint: tint)) }
    }

    private func button(for chip: ActionChip, tint: UIColor) -> UIButton {
        var configuration = UIButton.Configuration.tinted()
        configuration.title = chip.title
        configuration.image = UIImage(systemName: chip.symbol)
        configuration.imagePadding = 6
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .footnote)
        configuration.buttonSize = .small
        configuration.cornerStyle = .capsule
        configuration.titleLineBreakMode = .byTruncatingTail
        let button = ConfiguredButton(configuration: configuration)
        button.tintColor = tint
        button.accessibilityLabel = chip.accessibilityLabel
        button.accessibilityIdentifier = chip.accessibilityIdentifier
        button.addAction(UIAction { [weak self] _ in self?.onTap?(chip) }, for: .primaryActionTriggered)
        return button
    }

    private func stackForSize() {
        let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        row.axis = large ? .vertical : .horizontal
        scroller.isScrollEnabled = !large
    }
}
