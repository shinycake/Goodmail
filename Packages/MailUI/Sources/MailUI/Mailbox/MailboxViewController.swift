import MailCore
public import UIKit

/// The mailbox list. Renders `MailboxViewModel` through Observation and holds no logic of its own (ADR-011).
public final class MailboxViewController: UIViewController {
    let viewModel: MailboxViewModel
    private(set) var collectionView: UICollectionView!
    private(set) var dataSource: UICollectionViewDiffableDataSource<MailboxSection, ThreadSummary.ID>!
    /// The rows the list last took from the view model. Only `applySections` changes it.
    private(set) var shown = ShownRows()
    var firstRows = Signpost.Once(.mailboxFirstRows)
    private var observation: Task<Void, Never>?
    private(set) var swipes: SwipeActionsController!
    /// Quick actions under the pointer, in a desktop window.
    var hover: RowHover?
    /// Picks rows on clicks, in a desktop window (`configurePointerPicking`).
    var rowClicks: RowClicks?
    /// Drags rows onto mailboxes and out of the window. The list's drag delegate, which it doesn't keep.
    private var drag: ConversationDrag?
    let searchResults: SearchResultsController?
    /// A search asked for before the list was in a window, as from a Home Screen quick action at launch, which begins
    /// once the list appears (`beginSearch`). `nil` once begun.
    var searchToBegin: SearchQuery?
    /// Search, while browsing: a button in the navigation bar just inside Select, which opens the field there.
    /// Selecting takes it away, so the bar holds Select All, the title and Done.
    private(set) var search: UISearchController?
    let display: RowDisplay
    /// What an empty list shows.
    let empty: UIContentUnavailableConfiguration
    /// What the list shows in place of rows now. Only `updateEmptyState` changes it.
    var emptyState: EmptyState?
    /// Asks what shows again once a cleared Inbox has waited long enough for its page. Only `recheckEmptyState`
    /// changes it.
    var emptyRecheck: Task<Void, Never>?
    /// The scene an empty Inbox shows instead, behind the list; `nil` in every other mailbox.
    let inboxZero: InboxZeroModel?
    /// Where the scene is lent, so it can be taken back after the list has left the window.
    var inboxZeroLoan = InboxZeroLoan()
    /// Whether the rows that last left were ones the reader took away, which tells an Inbox they cleared from one
    /// found empty. Only `rowsShown` and `switchCategory` change it.
    private(set) var recentRemoval = RecentRemoval.none
    /// Threads just deleted forever from this list, with when, so their rows dissolve as they leave. A thread the
    /// store hasn't taken out by then left some other way, or not at all, and goes quietly.
    var deleted: [ThreadSummary.ID: ContinuousClock.Instant] = [:]
    /// Whether the list takes changes as they come. Only the transitions in `MailboxViewController+Removal` change it.
    var listMotion = ListMotion.free
    /// The suggestion the list shows above its rows, which its row follows. Only `showSuggestionShelf` changes it.
    let shownSuggestion = ShownSuggestion()
    /// Select All or Empty Trash, waiting for the store to list every thread. Only `whenEveryThread` changes it.
    var everyThreadWait: Task<Void, Never>?
    /// A swiped row's Snooze, waiting for its suggested times before it asks until when. Only `askToSnooze` changes it.
    private var snoozeAsk: Task<Void, Never>?

    private(set) var browsingToolbarItems: [UIBarButtonItem] = []
    /// The buttons at the ends of the browsing toolbar: the drafts pill, when the window has one, and Compose.
    private var browsingEnds: [UIBarButtonItem] = []
    /// Tells the drafts pill how many messages are minimized; `nil` for a list with no pill, as search's results.
    private let draftsDock: DraftsDock?
    /// The leading end of the browsing toolbar, while messages are minimized.
    private(set) var draftsPill: DraftsPillItem?
    private lazy var problemsItem = AccountProblemsItem { [weak self] notices in self?.explain(notices) }
    lazy var select = SelectItem { [weak self] in self?.setEditing(true, animated: true) }
    /// The Inbox's category menu, when the list is split into categories.
    private let categoryButton: UIButton?
    private let categoryItem: UIBarButtonItem?
    /// The filter button in the navigation bar, while the list can be filtered.
    lazy var filterButton = FilterButton { [weak self] in self?.setFilter($0) }
    /// New Message at the top of the list on a desktop window, whose list has no toolbar at the bottom.
    private var windowCompose: UIBarButtonItem?
    /// Action bar shown along the bottom of a desktop window's list while Select mode is on.
    private(set) var selectionToolbar: UIToolbar?

    /// `searchResults`, when given, adds search to the navigation bar. `empty` is what an empty list shows: by
    /// default the mailbox's symbol and "No Mail". `display` is how its rows look. `draftsDock`, when given, puts the
    /// window's drafts pill at the toolbar's leading end.
    public init(
        viewModel: MailboxViewModel, searchResults: SearchResultsController? = nil,
        empty: UIContentUnavailableConfiguration? = nil, display: RowDisplay = Preferences.rowDisplay,
        draftsDock: DraftsDock? = nil
    ) {
        self.viewModel = viewModel
        self.draftsDock = draftsDock
        self.display = display
        self.searchResults = searchResults
        self.empty = empty ?? Self.noMail(in: viewModel.mailbox)
        // Only the Inbox celebrates being empty, and only with its own empty state.
        inboxZero = empty == nil && viewModel.mailbox.labelID == SystemLabel.inbox ? InboxZeroModel() : nil
        categoryButton = viewModel.category == nil ? nil : Self.categoryButton()
        categoryItem = categoryButton.map { UIBarButtonItem(customView: $0) }
        super.init(nibName: nil, bundle: nil)
        title = viewModel.title
        navigationItem.largeTitleDisplayMode = .always
        // The sidebar button stands in for the back button (`browsingLeadingItems`); a root list has neither.
        navigationItem.hidesBackButton = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Programmatic UI only") }

    deinit {
        observation?.cancel()
        emptyRecheck?.cancel()
        everyThreadWait?.cancel()
        snoozeAsk?.cancel()
        if case .dissolving(_, let release) = listMotion { release.cancel() }
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        var list = UICollectionLayoutListConfiguration(appearance: .plain)
        list.headerMode = .supplementary
        list.separatorConfiguration.bottomSeparatorInsets.leading = ThreadRowMetrics.textLeadingInset(for: display)
        collectionView = UICollectionView(
            frame: view.bounds, collectionViewLayout: makeLayout(list))
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.accessibilityIdentifier = "mailbox"
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.allowsMultipleSelectionDuringEditing = true
        collectionView.refreshControl = UIRefreshControl(
            frame: .zero,
            primaryAction: UIAction { [weak self] _ in self?.viewModel.getMail() }
        )
        view.addSubview(collectionView)
        if let inboxZero { installInboxZero(inboxZero) }
        configureDataSource()
        noteListBuilt()
        configureSwipes()
        configureDrag()
        configurePointerPicking()
        configureHover()
        installSearch()
        // Each bar gets its own item: one item in two bars has one view, which the hidden bar can take.
        windowCompose = picksWithPointer ? windowComposeItem() : nil
        if picksWithPointer {
            if let title = select.item.title { BarToolTips.set(select.item, title) }
            let bar = UIToolbar()
            bar.isHidden = true
            bar.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(bar)
            NSLayoutConstraint.activate([
                bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                bar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
            selectionToolbar = bar
        }
        filterButton.look = picksWithPointer ? .desktop : .touch
        // A Mac toolbar's controls are plain glyphs and text, so the category reads in the label color there.
        categoryButton?.configuration?.baseForegroundColor = picksWithPointer ? .label : nil
        let compose = composeItem()
        navigationItem.rightBarButtonItems = browsingTrailingItems
        // New Message is the last to go into More when the toolbar runs short, as in a bar down iPhone Duo's side.
        compose.visibilityPriority = .high
        draftsPill = draftsDock?.makePill(for: self)
        browsingToolbarItems = [
            draftsPill?.item ?? .flexibleSpace(), .flexibleSpace(), problemsItem.item, .flexibleSpace(), compose,
        ]
        browsingEnds = [draftsPill?.item, compose].compactMap(\.self)
        toolbarItems = browsingToolbarItems
        registerForTraitChanges([UITraitVerticalSizeClass.self]) { (list: MailboxViewController, _) in
            list.placeToolbar(searching: list.search?.isActive == true, animated: false)
        }

        observation = Task { [viewModel] in await viewModel.observe() }
    }

    /// Shows this list's toolbar, or hides it: a desktop window's list has none, and a search in a column too short for
    /// both, as a phone's on its side, takes the toolbar's room for its results, as Mail does. Only while this list is
    /// the screen on top, since the screen pushed over it owns the toolbar then.
    func placeToolbar(searching: Bool, animated: Bool) {
        guard let navigationController, navigationController.topViewController === self else { return }
        let crowded = searching && traitCollection.verticalSizeClass == .compact
        navigationController.setToolbarHidden(picksWithPointer || crowded, animated: animated)
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // A sidebar shown over the list changes only its safe area, which neither scrolls it nor changes its insets.
        placeInboxZero()
    }

    /// Open swipe buttons are laid out for the row's old width, which also sets how far a full swipe goes; a new
    /// width closes them rather than leaving them half shown or one short drag from firing.
    public override func viewWillTransition(
        to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator
    ) {
        super.viewWillTransition(to: size, with: coordinator)
        if size.width != view.bounds.width { swipes.close(animated: false) }
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Touch leaves the open thread's row as the reader comes back to the list in a narrow window; beside the
        // reader, as a wide window shows the list again, and in a desktop window, the row stays marked.
        // Select mode keeps its pick on its rows.
        if !picksWithPointer, !isEditing, splitViewController?.isCollapsed != false {
            for indexPath in collectionView.indexPathsForSelectedItems ?? [] {
                collectionView.deselectItem(at: indexPath, animated: animated)
            }
            viewModel.unmarkOpenRow()
        }
        placeToolbar(searching: search?.isActive == true, animated: animated)
        navigationController?.navigationBar.prefersLargeTitles = true
        if !isEditing { navigationItem.leftBarButtonItems = browsingLeadingItems }
        wear(viewModel.theme)
    }

    public override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        lendInboxZero()
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if let searchToBegin { beginSearch(searchToBegin) }
        if picksWithPointer { becomeFirstResponder() }
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopAskingToSnooze()
    }

    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        lendInboxZero()
    }

    /// Search as a glass button in the navigation bar that expands into the field there, when there is search.
    private func installSearch() {
        guard let searchResults else { return }
        let search = UISearchController(searchResultsController: searchResults)
        search.searchResultsUpdater = searchResults
        search.delegate = self
        search.searchBar.placeholder = String(
            localized: "Search Mail", table: "Mailbox", bundle: .module, comment: "Placeholder of the search field")
        self.search = search
        navigationItem.searchController = search
        // A desktop window keeps the field open at the end of the window's toolbar, over the letter, as Mail does.
        navigationItem.preferredSearchBarPlacement = picksWithPointer ? .integrated : .integratedButton
        navigationItem.searchBarPlacementAllowsExternalIntegration = picksWithPointer
        // In the navigation bar on every device, at the corner beside Select. The toolbar's leading end is the drafts pill's. Set
        // once, before the first layout, so rotating or collapsing can't move the button between bars.
        navigationItem.searchBarPlacementAllowsToolbarIntegration = false
        definesPresentationContext = true
    }

    /// The trailing items while browsing: Select, while there are threads to select, beside New Message on a desktop
    /// window. The system places the search button beside them, at the corner. Placed by hand among these items, the
    /// search button's pressed glass outlived its morph into the field and hung under the field's leading end as a blank
    /// capsule until the field took focus.
    var browsingTrailingItems: [UIBarButtonItem] {
        let lead = [windowCompose, viewModel.actions == nil ? nil : select.item].compactMap(\.self)
        return lead + (viewModel.offersFilter ? [filterButton.item] : [])
    }

    /// The leading items while browsing: the sidebar button when the mailboxes are behind this list, then the
    /// category menu.
    var browsingLeadingItems: [UIBarButtonItem] {
        [sidebarBackItem(), categoryItem].compactMap(\.self)
    }

    /// Called by UIKit whenever an observed view-model property changes.
    public override func updateProperties() {
        super.updateProperties()
        // A label's list learns its name once it is read off the main actor; Select mode titles itself.
        if !isEditing { title = viewModel.title }
        showRows()
        if problemsItem.show(viewModel.problems) { toolbarEndsChanged() }
        showFilter()
        if let categoryButton, let category = viewModel.category {
            Self.update(categoryButton, selected: category, unreadCounts: viewModel.categoryUnreadCounts) {
                [weak self] in self?.show($0)
            }
        }
        if !viewModel.isRefreshing, collectionView.refreshControl?.isRefreshing == true {
            collectionView.refreshControl?.endRefreshing()
        }
    }

    /// Asks about the accounts' sync problems, each with its fix.
    private func explain(_ notices: [AccountProblemNotice]) {
        let alert = UIAlertController.accountProblems(notices) { [weak self] notice in
            self?.viewModel.fix(notice)
        }
        present(alert, animated: true)
    }

    /// The one way the list switches category. What the reader asked before says nothing of how this category comes
    /// to be empty, even when its rows leave after the switch, as at the end of a flight into a box.
    func switchCategory(to category: InboxCategory) {
        // Rows that leave until this category's first answer is in are the last one's going, not the reader's.
        recentRemoval = .switching
        viewModel.select(category)
    }

    /// Switches to `category`'s threads, from the top.
    func show(_ category: InboxCategory) {
        switchCategory(to: category)
        scrollToTop()
    }

    private func configureSwipes() {
        swipes = SwipeActionsController(
            collectionView: collectionView,
            rowID: { [weak self] in self?.dataSource.itemIdentifier(for: $0) },
            indexPath: { [weak self] in self?.dataSource.indexPath(for: $0) })
        swipes.actions = { [weak self] id, side in
            guard let self, !isEditing else { return [] }
            return swipeActions(for: id, on: side)
        }
        swipes.openSettings = { [weak self] in self?.viewModel.openSwipeSettings() }
        swipes.didOpenRow = { [weak self] in self?.hover?.refresh() }
    }

    private func swipeActions(for id: ThreadSummary.ID, on side: SwipeSide) -> [SwipeAction] {
        guard let thread = shown[id] else { return [] }
        return viewModel.swipeActions(for: thread, on: side).map { swipeAction($0, for: id) }
    }

    /// What a swipe button, or a quick action, does to the row `id`.
    func swipeAction(_ button: MailboxViewModel.SwipeButton, for id: ThreadSummary.ID) -> SwipeAction {
        switch button.swipe {
        case .perform(let action):
            SwipeAction(
                title: action.title, symbol: action.symbol, tint: button.tint, color: button.choice.color,
                stow: action.stow
            ) {
                [weak self] stowing in
                guard let self else { return }
                guard let stowing else { return perform(action, on: [id]) }
                stow([id], into: stowing.box, doing: action, then: stowing.done)
            }
        case .snooze:
            SwipeAction(
                title: String(
                    localized: "Snooze", table: "Actions", bundle: .module,
                    comment: "Hides threads until a later time"),
                symbol: "clock", tint: button.tint, color: button.choice.color,
                // A desktop window's button opens the Snooze menu a right-click shows, where the suggestions fill in
                // as they come; a touch window's opens the sheet, since a swipe has no menu to open.
                menu: picksWithPointer
                    ? .snooze(from: self, smart: viewModel.smartSnoozeOffer(for: [id])) {
                        [weak self] date in self?.viewModel.snooze([id], until: date)
                    } : nil
            ) { [weak self] _ in self?.askToSnooze(id) }
        }
    }

    /// Asks until when, pointing at the thread's row, with the times its email suggests first, then snoozes it.
    private func askToSnooze(_ id: ThreadSummary.ID) {
        snoozeAsk?.cancel()
        snoozeAsk = Task { [weak self, viewModel] in
            let suggested = await viewModel.sheetSnoozeReading(for: id)
            // Moving on while the suggestions come, by opening a row, scrolling or leaving, cancels the question.
            guard let self, !Task.isCancelled, viewIfLoaded?.window != nil, presentedViewController == nil else {
                return
            }
            let cell = dataSource.indexPath(for: id).flatMap(collectionView.cellForItem(at:))
            SnoozeSheetViewController.present(from: self, source: cell ?? collectionView, suggested: suggested) {
                [weak self] date in self?.viewModel.snooze([id], until: date)
            }
        }
    }

    /// Drops a swiped row's Snooze that still waits for its suggestions, once the person has moved on.
    private func stopAskingToSnooze() {
        snoozeAsk?.cancel()
        snoozeAsk = nil
    }

    private func configureDataSource() {
        let row = UICollectionView.CellRegistration<UICollectionViewListCell, ThreadSummary.ID> {
            [weak self] cell, _, id in
            guard let self, let thread = shown[id] else { return }
            cell.accessories = [.multiselect(displayed: .whenEditing)]
            // A row that went into a box left its cell's content hidden.
            cell.contentView.alpha = 1
            cell.contentConfiguration = ThreadRowConfiguration(
                thread: thread,
                dateText: viewModel.dateText(for: thread),
                account: viewModel.rowAccount(for: thread),
                display: display
            )
            // The open thread stays selected beside the list on iPad; a light tint keeps its text readable.
            cell.configurationUpdateHandler = { cell, state in
                var background = UIBackgroundConfiguration.listCell().updated(for: state)
                if state.isSelected || state.isHighlighted {
                    background.backgroundColor = .tintColor.withAlphaComponent(0.14)
                }
                cell.backgroundConfiguration = background.kept(toSafeAreaOf: cell)
            }
            // A press from an assistive app picks the row as a click does, since a desktop list's clicks are its own.
            (cell.contentView as? ThreadRowContentView)?.activate =
                picksWithPointer ? { [weak self] in self?.click(id, .plain) } : nil
            // VoiceOver reaches the swipe actions through the rotor.
            cell.accessibilityCustomActions =
                (swipeActions(for: id, on: .right)
                + swipeActions(for: id, on: .left)).map { action in
                    UIAccessibilityCustomAction(name: action.title) { _ in
                        action.handler(nil)
                        return true
                    }
                }
        }
        let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] cell, _, indexPath in
            guard let self, let section = dataSource.sectionIdentifier(for: indexPath.section) else { return }
            title(cell, as: section)
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { view, indexPath, id in
            view.dequeueConfiguredReusableCell(using: row, for: indexPath, item: id)
        }
        let suggestion = suggestionRegistration()
        dataSource.supplementaryViewProvider = { view, kind, indexPath in
            kind == Self.suggestionKind
                ? view.dequeueConfiguredReusableSupplementary(using: suggestion, for: indexPath)
                : view.dequeueConfiguredReusableSupplementary(using: header, for: indexPath)
        }
    }

    private func title(_ header: UICollectionViewListCell, as section: MailboxSection) {
        var content = UIListContentConfiguration.header()
        content.text = shown.title(of: section)
        // Search by meaning's finds carry Apple Intelligence's symbol, as everything its models make does.
        content.image = section == .related ? UIImage(systemName: "apple.intelligence") : nil
        header.contentConfiguration = content
        header.backgroundConfiguration = .pinnedHeader(in: header)
    }

    /// Shows the view model's rows, what it picks or reads on them, and in Select mode what the bars say of the
    /// pick. After the list stood still, the held-back changes and any row that came back meanwhile, as on a quick
    /// Undo, show at once. Rows that changed place slide to where they now are, or with `animated` false are there
    /// at once.
    func showRows(animated: Bool = true) {
        applySections(viewModel.sections, animated: animated)
        showPick()
        updateEmptyState()
        // The bars hold still with the list: threads going into a box leave the toolbar as it was until they are in.
        if isEditing, case .free = listMotion { updateSelectionChrome() }
        showSuggestionShelf()
    }

    private func applySections(_ sections: [MailboxViewModel.Section], animated: Bool) {
        guard case .free = listMotion else { return }
        // The same rows again, as each time the pick changes: listing and comparing 50,000 of them once more took
        // most of a second, on every tap in Select mode.
        let change: ShownRows.Change
        switch shown.taking(sections) {
        case .same(let rows):
            shown = rows
            return rowsShown(leaving: [])
        case .changed(let changed): change = changed
        }
        if dissolveDeleted(leaving: change.rows) { return }
        let opening = shown.isEmpty
        shown = change.rows
        dataSource.apply(change.snapshot, animatingDifferences: animated && view.window != nil)
        rowsShown(leaving: change.left)
        // Headers are retitled in place. Reloading their sections would reload every row in them too, and a row
        // reloaded while a gap above it closes and select mode ends could be left blurred mid-crossfade.
        for section in change.retitled {
            guard let index = dataSource.index(for: section) else { continue }
            let header = collectionView.supplementaryView(
                forElementKind: UICollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: index))
            if let header = header as? UICollectionViewListCell { title(header, as: section) }
        }
        swipes.rowsDidChange()
        hover?.refresh()
        // A list built while a conversation is open, as when the window widens, opens on its row.
        if opening { revealReadRow() }
    }

    /// The list shows the view model's rows, and no longer those of `left` that it showed before. None may have left
    /// and the store's answer still be new, as in a category that has no mail.
    private func rowsShown(leaving left: [ThreadSummary]) {
        recentRemoval.rowsLeft(
            left, answered: viewModel.listing.hasAnswered, in: viewModel.mailbox, asked: viewModel.actions?.lastAsked,
            at: .now)
        noteListShown()
    }
}

extension MailboxViewController: UICollectionViewDelegate {
    public func collectionView(
        _ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath
    ) {
        if let id = dataSource.itemIdentifier(for: indexPath) { viewModel.readAhead([id], because: .visible) }
        showPick(on: cell, at: indexPath)
        let snapshot = dataSource.snapshot()
        guard let section = dataSource.sectionIdentifier(for: indexPath.section) else { return }
        let before = snapshot.sectionIdentifiers.prefix { $0 != section }
            .reduce(0) { $0 + snapshot.numberOfItems(inSection: $1) }
        // Near the end, the list reads further, from the store or the service.
        viewModel.show(row: before + indexPath.item)
    }

    public func collectionView(
        _ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath
    ) {
        swipes.cellDidEndDisplaying(cell)
        hover?.cellDidEndDisplaying(cell)
    }

    public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        swipes.close()
        stopAskingToSnooze()
    }

    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        hover?.refresh()
        placeInboxZero()
    }

    public func scrollViewDidChangeAdjustedContentInset(_ scrollView: UIScrollView) {
        placeInboxZero()
    }

    /// A desktop window's clicks pick through `RowClicks` in every mode: a Mac collection view's own click picks that
    /// row alone, even in Select mode. On touch a tap in Select mode toggles its checkmark; otherwise a tap while
    /// swipe actions are open just closes them.
    public func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        guard !picksWithPointer else { return false }
        return isEditing || !swipes.close()
    }

    public func collectionView(_ collectionView: UICollectionView, shouldDeselectItemAt indexPath: IndexPath) -> Bool {
        !picksWithPointer
    }

    /// A row held under the finger is likely to open, so its bodies start downloading before the tap ends.
    public func collectionView(_ collectionView: UICollectionView, didHighlightItemAt indexPath: IndexPath) {
        guard !isEditing, let id = dataSource.itemIdentifier(for: indexPath) else { return }
        viewModel.readAhead([id], because: .touched)
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let id = dataSource.itemIdentifier(for: indexPath) else { return }
        stopAskingToSnooze()
        if isEditing { return viewModel.tapped(id, picked: true) }
        if navigationController == nil {
            // Search results sit outside the navigation stack, so they never see the reader close to deselect then.
            collectionView.deselectItem(at: indexPath, animated: true)
            viewModel.unmarkOpenRow()
        } else {
            viewModel.tappedOpen(id)
        }
        viewModel.open(id)
    }

    public func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
        guard isEditing, let id = dataSource.itemIdentifier(for: indexPath) else { return }
        viewModel.tapped(id, picked: false)
    }

    public func collectionView(
        _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        if picksWithPointer { return pointerMenu(at: point, fallback: indexPaths) }
        guard !isEditing, indexPaths.count == 1, let id = indexPaths.first.flatMap(dataSource.itemIdentifier(for:)),
            let thread = shown[id]
        else { return nil }
        swipes.close()
        return ThreadMenu.configuration(for: thread, viewModel: viewModel, presenter: self) { [weak self] in
            self?.perform($0, on: [id])
        }
    }

    /// Tapping the preview opens the thread it shows.
    public func collectionView(
        _ collectionView: UICollectionView,
        willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
        animator: any UIContextMenuInteractionCommitAnimating
    ) {
        guard let id = (configuration.identifier as? ThreadMenu.Identifier)?.thread else { return }
        animator.addCompletion { [weak self] in self?.viewModel.open(id) }
    }
}

extension MailboxViewController {
    private func configureDrag() {
        guard
            let carry = ConversationCarry(
                style: viewModel.interaction, window: { [viewModel] in viewModel.newWindow(for: $0) },
                sources: viewModel.conversationSources, supportsWindows: UIApplication.shared.supportsMultipleScenes)
        else { return }
        let drag = ConversationDrag(
            threads: { [weak self] indexPath in
                guard let self, !isEditing, let id = dataSource.itemIdentifier(for: indexPath) else { return [] }
                let ids = picksWithPointer ? viewModel.menuTargets(for: id) : [id]
                return ids.compactMap { self.shown[$0] }
            },
            carry: carry, mailbox: viewModel.mailbox, willBegin: { [weak self] in self?.swipes.close() })
        self.drag = drag
        collectionView.dragDelegate = drag
    }
}

// MARK: - The undo toast

extension MailboxViewController: UndoToastLane {
    /// Browsing, the toolbar holds the drafts pill, while it shows, and Compose at its ends, and the account status
    /// between them when an account has a problem. Selecting fills it with actions.
    var toolbarEnds: [UIBarButtonItem] {
        guard !isEditing, problemsItem.item.isHidden else { return [] }
        return browsingEnds.filter { !$0.isHidden }
    }
}
