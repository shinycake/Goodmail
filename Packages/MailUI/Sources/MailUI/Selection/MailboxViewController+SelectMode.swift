import MailCore
import UIKit

/// Select mode: picking several threads with checkmarks, Select All, and acting on the pick from the toolbar. The
/// view model holds the pick from the moment the mode begins until it ends (`ListSelection`), and the rows on screen
/// show it (`showPick`).
extension MailboxViewController {
    /// Starts Select mode with `initial` rows already checked, as from a ⌘-click or ⇧-click on a desktop window.
    func beginSelecting(_ initial: [ThreadSummary.ID], animated: Bool = true) {
        if !isEditing { setEditing(true, animated: animated) }
        guard !initial.isEmpty else { return }
        viewModel.pick(only: initial)
        showPick()
        updateSelectionChrome()
    }

    public override func setEditing(_ editing: Bool, animated: Bool) {
        let wasEditing = isEditing
        super.setEditing(editing, animated: animated)
        guard editing != wasEditing else { return }
        swipes.close(animated: animated)
        if editing {
            // Select mode begins with nothing picked, whichever row was open beside the list.
            collectionView.isEditing = true
            viewModel.pick(only: [])
            showPick()
        } else {
            viewModel.doneSelecting()
            // The rows drop the pick at once, rather than row by row as the collection view would.
            clearSelection()
            collectionView.isEditing = false
        }
        // Selecting has no search; the system takes its button away with the controller.
        navigationItem.searchController = editing ? nil : search
        if editing {
            navigationItem.rightBarButtonItems = [
                UIBarButtonItem(
                    systemItem: .done,
                    primaryAction: UIAction { [weak self] _ in self?.setEditing(false, animated: true) })
            ]
            if let selectionToolbar {
                selectionToolbar.isHidden = false
                let height = selectionToolbar.intrinsicContentSize.height
                additionalSafeAreaInsets.bottom = height > 0 ? height : 36
            }
            updateSelectionChrome()
        } else {
            navigationItem.rightBarButtonItems = browsingTrailingItems
            navigationItem.leftBarButtonItems = browsingLeadingItems
            title = viewModel.title
            if let selectionToolbar {
                selectionToolbar.isHidden = true
                selectionToolbar.setItems([], animated: false)
                additionalSafeAreaInsets.bottom = 0
            } else {
                setToolbarItems(browsingToolbarItems, animated: animated)
            }
            if picksWithPointer { becomeFirstResponder() }
        }
        toolbarEndsChanged()
    }

    /// The picked threads, as the view model holds them.
    var selectedIDs: [ThreadSummary.ID] { viewModel.selectedIDs }

    /// Shows the title, Select All and the toolbar's actions for what is picked now. The list's update shows them
    /// each time the pick or the rows change (`showRows`).
    func updateSelectionChrome() {
        let chrome = viewModel.selectionChrome
        title =
            chrome.isEmpty
            ? viewModel.title
            : String(
                localized: "\(chrome.count) Selected", table: "Mailbox", bundle: .module,
                comment: "Title while selecting threads")
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: chrome.everyRowPicked
                ? String(localized: "Deselect All", table: "Mailbox", bundle: .module, comment: "Clears the selection")
                : String(
                    localized: "Select All", table: "Mailbox", bundle: .module,
                    comment: "Selects every thread in the list"),
            primaryAction: UIAction { [weak self] _ in self?.selectEveryRow(!chrome.everyRowPicked) })

        let items = chrome.actions.map { action in
            let emptiesTrash = chrome.emptiesTrash(with: action)
            // Words, not the symbol, since it does more than the selected-threads button it replaces.
            let item = UIBarButtonItem(
                title: emptiesTrash ? DeleteForeverScope.trash(0).actionTitle : action.title,
                image: emptiesTrash ? nil : UIImage(systemName: action.symbol),
                primaryAction: UIAction { [weak self] _ in
                    guard let self else { return }
                    performOnSelection(action, all: emptiesTrash)
                })
            item.isEnabled = chrome.allows(action)
            // The last to fold into More.
            if chrome.away.contains(action) { item.visibilityPriority = .high }
            return item
        }
        let organizers = chrome.organizers.map { organizer in
            let item =
                switch organizer {
                case .labels: UIBarButtonItem.changeLabels { [weak self] in self?.organize { $0.changeLabels(of: $1) } }
                case .move: UIBarButtonItem.move { [weak self] in self?.organize { $0.move($1) } }
                case .snooze:
                    UIBarButtonItem.snooze(from: self) { [weak self] date in
                        self?.organize { $0.snooze($1, until: date) }
                    }
                case .pin(let pin): UIBarButtonItem.pin(pin) { [weak self] in self?.organize { $0.pin($1, pin) } }
                }
            item.isEnabled = chrome.allows(organizer)
            return item
        }
        let barItems = Array(items.prefix(1)) + organizers + [.flexibleSpace()] + items.dropFirst()
        if let selectionToolbar {
            selectionToolbar.setItems(barItems, animated: false)
        } else {
            setToolbarItems(barItems, animated: false)
        }
    }

    /// Does `act` to the picked threads and stops selecting.
    private func organize(_ act: (MailboxViewModel, [ThreadSummary.ID]) -> Void) {
        act(viewModel, selectedIDs)
        setEditing(false, animated: true)
    }

    /// Select All, once the store has listed every thread, or Deselect All.
    private func selectEveryRow(_ select: Bool) {
        guard select else {
            viewModel.pick(only: [])
            return showRows()
        }
        pickOfEveryThread { [weak self] list in
            // Done may have ended Select mode before the wait began, so nothing else lets the whole mailbox go.
            guard self?.isEditing == true else { return list.letGo(.selectAll) }
            list.pick(only: list.rows)
        }
    }

    /// Performs `action` on the selected threads, or with `all` empties Trash, and stops selecting.
    func performOnSelection(_ action: ThreadAction, all: Bool = false) {
        if all { return emptyTrash() }
        let ids = selectedIDs
        guard let kind = action.stow, Motion.playsRemovals, let window = view.window else {
            return perform(action, on: ids) { [weak self] in self?.setEditing(false, animated: true) }
        }
        // The action's button may be in the toolbar's overflow menu, so a box pops up above the toolbar to take them.
        let badge = StowBadgeView(kind: kind)
        // Well above the toolbar and the confirmation that shows over it, still within reach of the lower rows, and
        // off iPhone Duo's fold.
        badge.show(at: CGPoint(x: window.foldLane.midX, y: window.bounds.height * 0.72), in: window)
        stow(ids, into: badge.box, doing: action) { [weak self] in
            badge.dismiss()
            self?.setEditing(false, animated: true)
        }
        // A list that wasn't free to fly them has put them away already, and Select mode has ended with that.
        guard isEditing else { return }
        // Their rows lose the selection tint once lifted off, so no tinted gaps are left behind. The toolbar keeps
        // what it showed until they are in.
        viewModel.pick(only: [])
        showPick()
    }
}
