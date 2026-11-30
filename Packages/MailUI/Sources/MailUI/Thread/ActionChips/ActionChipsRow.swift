import MailCore
import UIKit

/// A row of small buttons under a conversation's subject, one for each thing it lets the reader do in a tap: follow a
/// package, check in, add a booking to the calendar, find the place. Each is as wide as its title, side by side from
/// the leading edge, in either direction of text. When they don't fit side by side, or at accessibility sizes, they
/// stack, so none is ever cut off or hidden past the edge.
final class ActionChipsRow: UIView {
    /// Asked with the chip the reader tapped.
    var onTap: ((ActionChip) -> Void)?

    private let row = UIStackView()
    private var shown: [ActionChip] = []
    private var tint: UIColor?

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "action-chips"
        row.spacing = 8
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: layoutMarginsGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: layoutMarginsGuide.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: layoutMarginsGuide.leadingAnchor),
            // As wide as the chips, not the view, so one chip stays a chip.
            row.trailingAnchor.constraint(lessThanOrEqualTo: layoutMarginsGuide.trailingAnchor),
        ])
        directionalLayoutMargins = .zero
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
            self.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Programmatic UI only") }

    func configure(_ chips: [ActionChip], tint: UIColor) {
        guard chips != shown || tint != self.tint else { return }
        shown = chips
        self.tint = tint
        for view in row.arrangedSubviews { view.removeFromSuperview() }
        for chip in chips { row.addArrangedSubview(button(for: chip, tint: tint)) }
        setNeedsLayout()
    }

    /// Side by side when every chip fits at its full title, otherwise one above the other. Each is measured on one
    /// line: a chip's intrinsic size wraps its title at the width it was last given, so once squeezed side by side
    /// it would measure as fitting and stay squeezed, wrapped onto two lines.
    override func layoutSubviews() {
        let chips = row.arrangedSubviews
        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let width =
            chips.map { $0.sizeThatFits(unbounded).width }.reduce(0, +)
            + row.spacing * CGFloat(max(chips.count - 1, 0))
        let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let axis: NSLayoutConstraint.Axis =
            large || width > layoutMarginsGuide.layoutFrame.width ? .vertical : .horizontal
        if row.axis != axis {
            row.axis = axis
            row.alignment = axis == .vertical ? .leading : .center
            // The row's height changed, so the reader's stack lays out again around it.
            superview?.setNeedsLayout()
        }
        super.layoutSubviews()
    }

    private func button(for chip: ActionChip, tint: UIColor) -> UIButton {
        var configuration = UIButton.Configuration.tinted()
        configuration.title = chip.title
        configuration.image = UIImage(systemName: chip.symbol)
        configuration.imagePadding = 6
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .footnote)
        configuration.buttonSize = .small
        configuration.cornerStyle = .capsule
        configuration.titleLineBreakMode = .byWordWrapping
        let button = ConfiguredButton(configuration: configuration)
        button.tintColor = tint
        button.accessibilityLabel = chip.accessibilityLabel
        button.accessibilityIdentifier = chip.accessibilityIdentifier
        button.addAction(UIAction { [weak self] _ in self?.onTap?(chip) }, for: .primaryActionTriggered)
        return button
    }
}
