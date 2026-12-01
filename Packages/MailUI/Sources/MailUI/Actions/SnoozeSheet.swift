import MailCore
import UIKit

/// The snooze times as a list in a sheet, for a swipe, which has no menu to open: the times the email suggests under
/// their own heading, each marked and saying when it is, then the usual times and Choose a Time, the same rows and
/// symbols the Snooze menu shows. The sheet is as tall as its rows, and on iPad a popover pointing at the swiped row.
final class SnoozeSheetViewController: UIViewController {
    nonisolated private enum Section: Hashable {
        case suggested, usual
    }

    /// Every row is one choice, so its place in `rows` is its identity.
    private struct Row {
        enum Pick {
            case until(Date)
            case chooseTime(initial: Date?)
        }

        let title: String
        let subtitle: String?
        let symbol: String
        let pick: Pick
    }

    private let suggestionsHeading: String?
    private let suggested: [Row]
    private let usual: [Row]
    private let until: (Date) -> Void
    private let chooseTime: (Date?) -> Void
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Int>!
    /// The height the rows need, which the sheet's detent follows.
    private var fittingHeight: CGFloat = 0

    /// `until` snoozes to a time picked here, `chooseTime` opens the picker for any other; both run once the sheet
    /// has closed.
    private init(
        suggested reading: SnoozeReading?, until: @escaping (Date) -> Void,
        chooseTime: @escaping (Date?) -> Void
    ) {
        let smart = reading.map { SmartSnooze.choices(for: $0) } ?? []
        let usual = LaterTime.snoozeChoices(at: .now)
        suggestionsHeading = smart.isEmpty ? nil : reading.map { SmartSnoozeMenu.heading(for: $0.source) }
        suggested = smart.map { choice in
            Row(
                title: choice.title, subtitle: ScheduledTime.text(for: choice.date),
                symbol: reading.map { SmartSnoozeMenu.symbol(for: $0.source) } ?? "sparkles",
                pick: .until(choice.date))
        }
        self.usual =
            usual.map { Row(title: $0.title, subtitle: nil, symbol: $0.symbol, pick: .until($0.date)) } + [
                Row(
                    title: SnoozeTitle.chooseTime, subtitle: nil, symbol: "calendar",
                    pick: .chooseTime(initial: usual.first?.date))
            ]
        self.until = until
        self.chooseTime = chooseTime
        super.init(nibName: nil, bundle: nil)
        title = SnoozeTitle.until
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Programmatic UI only") }

    /// Presents the sheet from `presenter`, pointing at `source` where it is a popover, led by the times `suggested`
    /// offers. The picker for another time opens from `presenter` once the sheet has closed.
    static func present(
        from presenter: UIViewController, source: UIView, suggested: SnoozeReading?,
        until: @escaping (Date) -> Void
    ) {
        let sheet = SnoozeSheetViewController(suggested: suggested, until: until) { [weak presenter] initial in
            guard let presenter else { return }
            LaterPickerViewController.presentSnooze(from: presenter, initial: initial, pick: until)
        }
        let navigation = UINavigationController(rootViewController: sheet)
        navigation.modalPresentationStyle = .popover
        if let popover = navigation.popoverPresentationController {
            popover.sourceView = source
            popover.sourceRect = source.bounds
            let compact = popover.adaptiveSheetPresentationController
            compact.detents = [
                // Half the screen until the rows have been laid out and say how tall they are.
                .custom { [weak sheet] context in
                    guard let fitting = sheet?.fittingHeight, fitting > 0 else { return context.maximumDetentValue / 2 }
                    return min(fitting, context.maximumDetentValue)
                },
                .large(),
            ]
            compact.prefersGrabberVisible = true
            compact.prefersScrollingExpandsWhenScrolledToEdge = false
        }
        presenter.present(navigation, animated: true)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        // Only the suggestions need a heading: it says where they come from, which the usual times don't share.
        let layout = UICollectionViewCompositionalLayout { [weak self] section, environment in
            var list = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
            list.headerMode = self?.dataSource.sectionIdentifier(for: section) == .suggested ? .supplementary : .none
            return .list(using: list, layoutEnvironment: environment)
        }
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.delegate = self
        view.addSubview(collectionView)

        let cell = UICollectionView.CellRegistration<UICollectionViewListCell, Row> { cell, _, row in
            var content = cell.defaultContentConfiguration()
            content.text = row.title
            content.secondaryText = row.subtitle
            content.secondaryTextProperties.color = .secondaryLabel
            content.image = UIImage(systemName: row.symbol)
            content.imageProperties.tintColor = .tintColor
            cell.contentConfiguration = content
            cell.accessibilityTraits.insert(.button)
        }
        let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] cell, _, _ in
            var content = cell.defaultContentConfiguration()
            content.text = self?.suggestionsHeading
            cell.contentConfiguration = content
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) {
            [weak self] view, path, item in
            guard let row = self?.row(item) else { return nil }
            return view.dequeueConfiguredReusableCell(using: cell, for: path, item: row)
        }
        dataSource.supplementaryViewProvider = { view, _, path in
            view.dequeueConfiguredReusableSupplementary(using: header, for: path)
        }
        var snapshot = NSDiffableDataSourceSnapshot<Section, Int>()
        if !suggested.isEmpty {
            snapshot.appendSections([.suggested])
            snapshot.appendItems(Array(suggested.indices))
        }
        snapshot.appendSections([.usual])
        snapshot.appendItems(usual.indices.map { suggested.count + $0 })
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The bar and the rows down to the last one, which change with the text size. The list's own padding below
        // it is left out: the sheet adds the home indicator's space under its detent.
        guard let bottom = lastRowBottom else { return }
        let height = collectionView.adjustedContentInset.top + bottom + 12
        guard abs(height - fittingHeight) > 0.5 else { return }
        fittingHeight = height
        navigationController?.preferredContentSize = CGSize(width: 375, height: height)
        guard let sheet = navigationController?.popoverPresentationController?.adaptiveSheetPresentationController
        else { return }
        sheet.animateChanges { sheet.invalidateDetents() }
    }

    /// Where the last row ends in the list, once it has been laid out.
    private var lastRowBottom: CGFloat? {
        let section = collectionView.numberOfSections - 1
        guard section >= 0, collectionView.numberOfItems(inSection: section) > 0 else { return nil }
        let last = IndexPath(item: collectionView.numberOfItems(inSection: section) - 1, section: section)
        return collectionView.collectionViewLayout.layoutAttributesForItem(at: last)?.frame.maxY
    }

    private func row(_ item: Int) -> Row? {
        let rows = suggested + usual
        return rows.indices.contains(item) ? rows[item] : nil
    }
}

extension SnoozeSheetViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath), let row = row(item) else { return }
        let until = until
        let chooseTime = chooseTime
        dismiss(animated: true) {
            switch row.pick {
            case .until(let date): until(date)
            case .chooseTime(let initial): chooseTime(initial)
            }
        }
    }
}
