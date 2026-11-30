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
    /// Each chip's width, set to its title's on one line, or the row's when that is wider. A chip's intrinsic size
    /// wraps its title at the width it was last given, so a chip left to it stays as narrow as it once was squeezed.
    private var widths: [NSLayoutConstraint] = []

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
        widths = chips.map { chip in
            let button = button(for: chip, tint: tint)
            row.addArrangedSubview(button)
            let width = button.widthAnchor.constraint(equalToConstant: 0)
            // Below required, so a row with no width yet can't break it.
            width.priority = .required - 1
            width.isActive = true
            return width
        }
        setNeedsLayout()
    }

    /// Side by side when every chip fits whole on one line, otherwise one above the other, each as wide as its title
    /// on one line or the row, whichever is narrower.
    override func layoutSubviews() {
        let available = layoutMarginsGuide.layoutFrame.width
        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let full = row.arrangedSubviews.map { $0.sizeThatFits(unbounded).width }
        for (width, title) in zip(widths, full) where width.constant != min(title, available) {
            width.constant = min(title, available)
        }
        let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let sideBySide = full.reduce(0, +) + row.spacing * CGFloat(max(full.count - 1, 0))
        let axis: NSLayoutConstraint.Axis = large || sideBySide > available ? .vertical : .horizontal
        if row.axis != axis {
            row.axis = axis
            row.alignment = axis == .vertical ? .leading : .center
            // The row's height changed, so the reader's stack lays out again around it.
            superview?.setNeedsLayout()
        }
        super.layoutSubviews()
    }

    private func button(for chip: ActionChip, tint: UIColor) -> UIButton {
        var configuration = chip.isDone ? UIButton.Configuration.gray() : .tinted()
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
