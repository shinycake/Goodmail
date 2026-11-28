import MailCore
import UIKit

/// The bottom of a conversation read as a chat: a message field docked to the keyboard, a + for files, and one
/// glass button that unfolds the mail actions (archive, trash, snooze, reply all…) above the field and folds them
/// away again. Everything sits in one glass container, so the tray grows out of its button as one piece of glass.
final class ChatComposerBar: UIView, UITextViewDelegate {
    /// Sends what was typed and attached, now or at the time picked by holding Send. The bar clears itself
    /// afterwards.
    var onSend: ((String, [DraftAttachment], SendTime) -> Void)?
    /// Opens what was typed and attached in the full composer, for formatting, recipients and the rest. The bar
    /// clears itself afterwards, as the composer now holds the reply.
    var onExpand: ((String, [DraftAttachment]) -> Void)?
    /// Tells the reader the bar's height changed, so the conversation keeps clear of it.
    var onResize: (() -> Void)?

    /// Whether the mail actions are unfolded. One place, `setTray`, moves between the two.
    private enum Tray {
        case folded
        case unfolded
    }

    private var tray = Tray.folded
    private(set) var attachments: [DraftAttachment] = []
    private let container = UIVisualEffectView(effect: UIGlassContainerEffect())
    private let actionsGlass = UIVisualEffectView()
    private let actionsRow = UIStackView()
    private let trayButton = ConfiguredButton(configuration: .glass())
    private let plusButton = ConfiguredButton(configuration: .glass())
    private let fieldGlass = UIVisualEffectView(effect: ChatComposerBar.glass())
    private let textView = UITextView()
    private let placeholder = UILabel()
    /// Filled, not glass: it sits on the field's glass, and glass doesn't stack on glass.
    private let sendButton = ConfiguredButton(configuration: .filled())
    /// Plain, on the field's glass beside Send, like Send it doesn't stack glass on glass.
    private let expandButton = ConfiguredButton(configuration: .plain())
    private let attachmentsView = ComposeAttachmentsView()
    /// Takes files for the reply being typed. Emptying the field hands it a new one, so what the last one was still
    /// preparing is dropped rather than landing in the next reply.
    private(set) lazy var picker = makePicker()
    /// Takes in what is dragged in from other apps or pasted: words where the caret is, files attached.
    private(set) lazy var intake = ContentIntake(
        room: { [unowned self] in attachments.room },
        accepts: { [unowned self] in !isHidden && !besideMessageBeingWritten },
        receive: { [unowned self] in receive($0) })
    /// A message being written on its card over the window, as beside a chat on iPad, takes drops rather than the
    /// chat's reply.
    private var besideMessageBeingWritten: Bool {
        (window?.rootViewController as? DraftShelfViewController)?.writing != nil
    }
    private lazy var textHeight = textView.heightAnchor.constraint(equalToConstant: 36)
    /// The tray above the attachments and the field; a hidden row takes no room.
    private lazy var column = UIStackView(arrangedSubviews: [actionsGlass, attachmentsView, row])
    private lazy var row = UIStackView(arrangedSubviews: [trayButton, plusButton, fieldGlass])

    static let maxLines: CGFloat = 6
    /// Send and Open in Composer, the circles inside the field.
    private static let fieldButtonSide: CGFloat = 36
    /// The space between the field's edge and its text or buttons.
    private static let fieldInset: CGFloat = 4

    /// The bar is a toolbar: its symbols keep a toolbar's size in fixed circles, and at the accessibility sizes
    /// holding one shows it large in the Large Content Viewer instead, as the system bars do.
    private static let symbol = UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)

    /// The field's text grows with the text size up to the first accessibility size, where the words still fit
    /// beside the buttons; a larger font would leave room for a few letters a line. Past that, each reply reads at
    /// the full size in the conversation above.
    private static var fieldFont: UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .preferredFont(
                forTextStyle: .body, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)),
            maximumPointSize: 28)
    }

    init() {
        super.init(frame: .zero)
        configureField()
        configureButtons()
        actionsRow.spacing = 4
        actionsRow.alignment = .center
        actionsRow.distribution = .equalSpacing
        attachmentsView.onRemove = { [weak self] id in
            self?.attachments.removeAll { $0.id == id }
            self?.attachmentsChanged()
        }

        actionsGlass.contentView.addSubview(actionsRow)
        fieldGlass.contentView.addSubview(textView)
        fieldGlass.contentView.addSubview(placeholder)
        fieldGlass.contentView.addSubview(sendButton)
        fieldGlass.contentView.addSubview(expandButton)
        row.spacing = 8
        row.alignment = .bottom
        column.axis = .vertical
        column.spacing = 10
        column.alignment = .fill
        column.isLayoutMarginsRelativeArrangement = true
        column.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
        container.contentView.addSubview(column)
        addSubview(container)
        for view in [container, column, actionsRow, textView, placeholder, sendButton, expandButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        let field = fieldGlass.contentView
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: topAnchor),
            container.bottomAnchor.constraint(equalTo: bottomAnchor),
            container.leadingAnchor.constraint(equalTo: leadingAnchor),
            container.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: container.contentView.topAnchor),
            column.bottomAnchor.constraint(equalTo: container.contentView.bottomAnchor),
            column.leadingAnchor.constraint(equalTo: container.contentView.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: container.contentView.trailingAnchor),

            actionsRow.topAnchor.constraint(equalTo: actionsGlass.contentView.topAnchor, constant: 4),
            actionsRow.bottomAnchor.constraint(equalTo: actionsGlass.contentView.bottomAnchor, constant: -4),
            actionsRow.leadingAnchor.constraint(equalTo: actionsGlass.contentView.leadingAnchor, constant: 8),
            actionsRow.trailingAnchor.constraint(equalTo: actionsGlass.contentView.trailingAnchor, constant: -8),

            textView.topAnchor.constraint(equalTo: field.topAnchor, constant: Self.fieldInset),
            textView.bottomAnchor.constraint(equalTo: field.bottomAnchor, constant: -Self.fieldInset),
            textView.leadingAnchor.constraint(equalTo: field.leadingAnchor, constant: 12),
            textView.trailingAnchor.constraint(equalTo: expandButton.leadingAnchor),
            expandButton.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor),
            expandButton.bottomAnchor.constraint(equalTo: field.bottomAnchor, constant: -Self.fieldInset),
            textHeight,
            placeholder.leadingAnchor.constraint(equalTo: textView.leadingAnchor, constant: 5),
            placeholder.trailingAnchor.constraint(lessThanOrEqualTo: textView.trailingAnchor),
            placeholder.centerYAnchor.constraint(equalTo: textView.centerYAnchor),
            sendButton.trailingAnchor.constraint(equalTo: field.trailingAnchor, constant: -Self.fieldInset),
            sendButton.bottomAnchor.constraint(equalTo: field.bottomAnchor, constant: -Self.fieldInset),
        ])
        // Holding a button at the accessibility sizes shows it in the Large Content Viewer.
        addInteraction(UILargeContentViewerInteraction())
        actionsGlass.alpha = 0
        actionsGlass.isHidden = true
        updateSend()
        fitText()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (bar: ChatComposerBar, _) in
            bar.fitText()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Programmatic UI only") }

    /// The screen the attachment pickers present from.
    weak var presenter: UIViewController? {
        didSet { picker.presenter = presenter }
    }

    private func makePicker() -> AttachmentPicker {
        let picker = AttachmentPicker(
            room: { [weak self] in self?.attachments.room ?? 0 }, add: { [weak self] in self?.attach($0) })
        picker.presenter = presenter
        return picker
    }

    /// The account's color, for the send button.
    func setAccentColor(_ color: UIColor) {
        sendButton.configuration?.baseBackgroundColor = color
        sendButton.configuration?.baseForegroundColor = color.readableInk
    }

    /// The mail actions the tray unfolds, as the reader's toolbar would show them.
    func setActions(_ items: [UIBarButtonItem]) {
        for view in actionsRow.arrangedSubviews { view.removeFromSuperview() }
        for item in items {
            actionsRow.addArrangedSubview(Self.button(for: item))
        }
    }

    /// What is typed and attached and not sent yet, or `nil` while there is nothing to send.
    var unsent: (text: String, attachments: [DraftAttachment])? {
        trimmedText.isEmpty && attachments.isEmpty ? nil : (trimmedText, attachments)
    }

    /// Whether the keyboard types into the reply field.
    var isTyping: Bool { textView.isFirstResponder }

    /// Hands over what is typed and attached and not sent, and empties the field: the reader keeps it as a draft as
    /// it goes.
    func takeUnsent() -> (text: String, attachments: [DraftAttachment])? {
        guard let unsent else { return nil }
        clear()
        return unsent
    }

    /// Folds the tray and stops preparing attachments: the reader is let go (`ThreadViewController.leave`).
    func finish() {
        setTray(.folded, animated: false)
        picker.finish()
        intake.cancel()
    }

    // MARK: Tray

    private func setTray(_ new: Tray, animated: Bool) {
        guard new != tray else { return }
        tray = new
        let unfolded = new == .unfolded
        trayButton.configuration?.image = UIImage(systemName: unfolded ? "xmark" : "ellipsis")
        trayButton.accessibilityLabel =
            unfolded
            ? String(
                localized: "Hide Mail Actions", table: "Thread", bundle: .module,
                comment: "Folds the chat's mail actions away")
            : String(
                localized: "Mail Actions", table: "Thread", bundle: .module,
                comment: "Unfolds archive, trash and the rest")
        let change = { [self] in
            actionsGlass.isHidden = !unfolded
            actionsGlass.effect = unfolded ? Self.glass() : nil
            actionsGlass.alpha = unfolded ? 1 : 0
            layoutIfNeeded()
            onResize?()
        }
        let focus = {
            SystemAccessibility.post(.layoutChanged, argument: unfolded ? self.actionsRow : self.trayButton)
        }
        guard animated else {
            change()
            focus()
            return
        }
        // The glass grows out of its button with a little give; with Reduce Motion it only fades.
        if SystemAccessibility.reducesMotion {
            UIView.animate(withDuration: 0.2, animations: change, completion: { _ in focus() })
        } else {
            UIView.animate(
                springDuration: 0.45, bounce: 0.2, initialSpringVelocity: 0, delay: 0, options: [],
                animations: change, completion: { _ in focus() })
        }
    }

    // MARK: Field

    private func configureField() {
        textView.font = Self.fieldFont
        // Unset, the text draws black, even in Dark Mode.
        textView.textColor = .label
        textView.adjustsFontForContentSizeCategory = true
        textView.accessibilityIdentifier = "chat.field"
        textView.backgroundColor = .clear
        textView.isScrollEnabled = false
        textView.delegate = self
        intake.accept(in: textView)
        textView.accessibilityLabel = String(
            localized: "Message", table: "Thread", bundle: .module,
            comment: "The chat's reply field, and its placeholder")
        placeholder.text = textView.accessibilityLabel
        placeholder.font = Self.fieldFont
        placeholder.adjustsFontForContentSizeCategory = true
        placeholder.accessibilityIdentifier = "chat.placeholder"
        placeholder.textColor = .placeholderText
        placeholder.isAccessibilityElement = false
        fieldGlass.cornerConfiguration = .capsule(maximumRadius: 22)
        actionsGlass.cornerConfiguration = .capsule()
    }

    private func configureButtons() {
        func circle(_ button: UIButton, symbol: String, label: String) {
            button.configuration?.image = UIImage(systemName: symbol)
            button.configuration?.preferredSymbolConfigurationForImage = Self.symbol
            button.configuration?.cornerStyle = .capsule
            button.configuration?.baseForegroundColor = .label
            button.accessibilityLabel = label
            button.largeContentTitle = label
            button.showsLargeContentViewer = true
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 44),
                button.heightAnchor.constraint(equalToConstant: 44),
            ])
        }
        circle(
            trayButton, symbol: "ellipsis",
            label: String(
                localized: "Mail Actions", table: "Thread", bundle: .module,
                comment: "Unfolds archive, trash and the rest"))
        trayButton.addAction(
            UIAction { [weak self] _ in
                guard let self else { return }
                setTray(tray == .folded ? .unfolded : .folded, animated: true)
            }, for: .primaryActionTriggered)
        circle(
            plusButton, symbol: "plus",
            label: String(localized: "Attach", table: "Thread", bundle: .module, comment: "Adds files to the message"))
        plusButton.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] in $0(self?.picker.actions() ?? []) }
        ])
        plusButton.showsMenuAsPrimaryAction = true

        sendButton.configuration?.image = UIImage(systemName: "arrow.up")
        sendButton.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
            pointSize: 15, weight: .semibold)
        sendButton.configuration?.cornerStyle = .capsule
        sendButton.accessibilityIdentifier = "chat.send"
        sendButton.accessibilityLabel = String(
            localized: "Send", table: "Thread", bundle: .module, comment: "Sends the chat reply")
        sendButton.largeContentTitle = sendButton.accessibilityLabel
        sendButton.showsLargeContentViewer = true
        NSLayoutConstraint.activate([
            sendButton.widthAnchor.constraint(equalToConstant: Self.fieldButtonSide),
            sendButton.heightAnchor.constraint(equalToConstant: Self.fieldButtonSide),
        ])
        sendButton.addAction(UIAction { [weak self] _ in self?.send() }, for: .primaryActionTriggered)

        expandButton.configuration?.image = UIImage(systemName: "arrow.up.left.and.arrow.down.right")
        expandButton.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
            pointSize: 15, weight: .regular)
        expandButton.configuration?.baseForegroundColor = .secondaryLabel
        expandButton.accessibilityIdentifier = "chat.expand"
        expandButton.accessibilityLabel = String(
            localized: "Open in Composer", table: "ChatComposer", bundle: .module,
            comment: "Opens the chat reply in the full composer, with formatting and recipients")
        expandButton.largeContentTitle = expandButton.accessibilityLabel
        expandButton.showsLargeContentViewer = true
        NSLayoutConstraint.activate([
            expandButton.widthAnchor.constraint(equalToConstant: Self.fieldButtonSide),
            expandButton.heightAnchor.constraint(equalToConstant: Self.fieldButtonSide),
        ])
        expandButton.addAction(UIAction { [weak self] _ in self?.expand() }, for: .primaryActionTriggered)
        // Holding Send offers later times, as the composer's Send Later does.
        sendButton.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] in $0(self?.sendLaterItems() ?? []) }
        ])
        sendButton.accessibilityHint = String(
            localized: "Hold to send later", table: "ChatDelivery", bundle: .module,
            comment: "VoiceOver hint on the chat's Send button")
    }

    /// The times on offer now, then a picker for any other.
    private func sendLaterItems() -> [UIMenuElement] {
        let title = String(
            localized: "Send Later", table: "Compose", bundle: .module, comment: "Menu of times to send a message")
        let choices = LaterTime.sendChoices(at: .now).map { choice in
            UIAction(title: choice.title, image: UIImage(systemName: choice.symbol)) { [weak self] _ in
                self?.send(at: .at(choice.date))
            }
        }
        let pick = UIAction(
            title: String(
                localized: "Choose a Time…", table: "Compose", bundle: .module,
                comment: "Picks a later time from a calendar"),
            image: UIImage(systemName: "calendar")
        ) { [weak self] _ in
            guard let self, let presenter else { return }
            LaterPickerViewController.present(
                from: presenter, title: title,
                actionTitle: String(
                    localized: "Schedule", table: "Compose", bundle: .module,
                    comment: "Schedules the message for the picked time"),
                initial: LaterTime.sendChoices(at: .now).first?.date
            ) { [weak self] date in self?.send(at: .at(date)) }
        }
        return [UIMenu(title: title, options: .displayInline, children: choices + [pick])]
    }

    func textViewDidChange(_ textView: UITextView) {
        fitText()
        updateSend()
    }

    /// Grows the field with its text up to `maxLines`, then scrolls inside it.
    private func fitText() {
        let font = textView.font ?? Self.fieldFont
        // The field is never shorter than Send and Open in Composer, and one line sits in the middle of them: a fixed
        // inset around the Mac's smaller body text would leave Send sticking out of the field. Rounding down keeps
        // the iPhone's 7-point inset, and its field as tall as the + beside it.
        let margin = max(7, ((Self.fieldButtonSide - font.lineHeight) / 2).rounded(.down))
        if textView.textContainerInset.top != margin {
            textView.textContainerInset = UIEdgeInsets(top: margin, left: 0, bottom: margin, right: 0)
        }
        let maxHeight = (font.lineHeight * Self.maxLines + margin * 2).rounded(.up)
        let width = max(textView.bounds.width, 1)
        let fitting = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let height = min(max(fitting, Self.fieldButtonSide), maxHeight)
        textView.isScrollEnabled = fitting > maxHeight
        guard textHeight.constant != height else { return }
        textHeight.constant = height
        layoutIfNeeded()
        onResize?()
    }

    private var trimmedText: String {
        textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func updateSend() {
        placeholder.isHidden = !textView.text.isEmpty
        sendButton.isEnabled = unsent != nil
    }

    private func attach(_ attachment: DraftAttachment) {
        guard attachments.attachIfRoom(attachment) else { return tooLarge() }
        attachmentsChanged()
    }

    /// Puts what was dropped on the conversation into the reply: words where the caret is, files while they fit.
    func receive(_ loaded: SharedItems.Loaded) {
        if !loaded.content.body.isEmpty { textView.writeDropped(loaded.content.body) }
        var leftOut = loaded.leftOutFiles
        for file in loaded.content.files where !attachments.attachIfRoom(file) { leftOut = true }
        if !loaded.content.files.isEmpty { attachmentsChanged() }
        if leftOut { tooLarge() }
    }

    private func tooLarge() {
        presenter?.present(UIAlertController.fileTooLarge(), animated: true)
    }

    private func attachmentsChanged() {
        attachmentsView.show(attachments)
        updateSend()
        layoutIfNeeded()
        onResize?()
    }

    /// Sends what was typed and attached, as Send does, when there is something to send.
    func send(at time: SendTime = .now) {
        guard sendButton.isEnabled else { return }
        onSend?(trimmedText, attachments, time)
        clear()
    }

    /// Empties the field after its reply went, moved on or was kept: files still being prepared for it are dropped.
    private func clear() {
        picker.finish()
        picker = makePicker()
        textView.text = ""
        attachments = []
        attachmentsChanged()
        fitText()
    }

    private func expand() {
        onExpand?(trimmedText, attachments)
        clear()
    }

    // MARK: Helpers

    private static func glass() -> UIGlassEffect {
        let glass = UIGlassEffect()
        glass.isInteractive = true
        return glass
    }

    /// A toolbar item as a tray button: its tap, its menu, its symbol, and its title for VoiceOver.
    private static func button(for item: UIBarButtonItem) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = item.image
        configuration.preferredSymbolConfigurationForImage = symbol
        configuration.baseForegroundColor = .label
        let button = ConfiguredButton(configuration: configuration)
        if let action = item.primaryAction {
            button.addAction(action, for: .primaryActionTriggered)
        }
        button.menu = item.menu
        button.showsMenuAsPrimaryAction = item.primaryAction == nil
        button.accessibilityLabel = item.title ?? item.accessibilityLabel
        button.largeContentTitle = button.accessibilityLabel
        button.showsLargeContentViewer = true
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44),
        ])
        return button
    }
}
