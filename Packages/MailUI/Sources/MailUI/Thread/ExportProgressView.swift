import UIKit

/// The glass capsule along the bottom of the reader while a share or print is being made: it says so, with Cancel.
/// A PDF waits on every message's page and a `.zip` on every message's source too, which can take seconds, and with
/// nothing on screen the reader would take the tap as lost. A quick export is gone before the capsule shows.
final class ExportProgressView: UIView {
    /// How long an export runs before the capsule shows.
    private static let delay = Duration.milliseconds(400)

    private let label = UILabel()
    /// Shows the capsule once `delay` has passed; `dismiss` cancels it.
    private var appearing: Task<Void, Never>?

    /// `cancel` stops the export.
    init(cancel: @escaping () -> Void) {
        super.init(frame: .zero)
        alpha = 0
        let glass = UIVisualEffectView(effect: UIGlassEffect())
        glass.cornerConfiguration = .capsule()
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        label.text = String(
            localized: "Preparing…", table: "Print", bundle: .module,
            comment: "Shown while the conversation's files are made for sharing or print")
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        var configuration = UIButton.Configuration.plain()
        configuration.title = String(
            localized: "Cancel", table: "Print", bundle: .module, comment: "Stops making the files to share or print")
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
            var attributes = $0
            attributes.font = UIFont.preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
            return attributes
        }
        let cancelButton = ConfiguredButton(configuration: configuration)
        cancelButton.addAction(UIAction { _ in cancel() }, for: .primaryActionTriggered)
        let stack = UIStackView(arrangedSubviews: [spinner, label, cancelButton])
        stack.spacing = 10
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: glass.contentView.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor, constant: -6),
            stack.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor, constant: -8),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Programmatic UI only") }

    /// Places the capsule along the bottom of `view`, to show once the export has run for `delay`.
    func present(in view: UIView) {
        translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(self)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 12),
            bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -12),
        ])
        appearing = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.delay)) != nil, let self else { return }
            UIView.animate(withDuration: SystemAccessibility.reducesMotion ? 0 : 0.2) { self.alpha = 1 }
            SystemAccessibility.announce(label.text ?? "")
        }
    }

    /// Takes the capsule away, or keeps it from ever showing.
    func dismiss() {
        appearing?.cancel()
        removeFromSuperview()
    }
}
