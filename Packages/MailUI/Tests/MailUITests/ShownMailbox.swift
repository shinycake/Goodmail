import Foundation
import MailCore
import Testing
import UIKit

@testable import MailUI

/// A mailbox list of 300 threads on show for a test, laid out 400 by 800 points: room for about ten rows.
@MainActor
struct ShownMailbox {
    static let account = Account(
        id: AccountID(rawValue: "a"), email: "a@example.com", color: .teal, service: .gmail)
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let ids = (0..<300).map { ThreadSummary.ID(accountID: account.id, threadID: "t\($0)") }

    let controller: MailboxViewController
    let list: MailboxViewModel
    /// The stack the list is the root of, when it stands in for a mailbox's own list rather than a results list.
    private let navigation: UINavigationController?
    /// Says which threads hold files, as the store does once With Attachments asks.
    let attachments: AsyncThrowingStream<Set<ThreadSummary.ID>, any Error>.Continuation

    /// The threads, newest first and a minute apart, unread where `unread` says.
    static func threads(unread: (Int) -> Bool = { _ in false }) -> [ThreadSummary] {
        ids.enumerated().map { index, id in
            ThreadSummary(
                id: id, subject: "s", snippet: "", sender: Contact(name: nil, address: "x@example.com"),
                date: now - Double(index) * 60, isUnread: unread(index), messageCount: 1, labelIDs: ["INBOX"])
        }
    }

    /// `threads` listed in a window `interaction` drives, which can filter them. The list reads them whole, or with
    /// `windowed` a window at a time as a mailbox does (ADR-046), which shows the newest 200 first. With `inNavigation`
    /// it is the root of a navigation stack, as a mailbox's list is and a results list isn't.
    init(
        _ threads: [ThreadSummary] = threads(), interaction: InteractionStyle = .touch, windowed: Bool = false,
        inNavigation: Bool = false, actions: MailActions? = nil
    ) async {
        let source: ThreadSource =
            windowed
            ? .windowed { window in
                AsyncThrowingStream { feed in
                    guard let limit = window.limit, threads.count > limit else {
                        feed.yield(ThreadListing(whole: threads))
                        return
                    }
                    feed.yield(ThreadListing(threads: Array(threads.prefix(limit)), held: [], reach: .more))
                }
            }
            : .whole { AsyncThrowingStream { $0.yield(threads) } }
        let (holdingFiles, attachments) = AsyncThrowingStream<Set<ThreadSummary.ID>, any Error>.makeStream()
        self.attachments = attachments
        list = MailboxViewModel(
            accounts: [Self.account], source: .flat(source), didChangeFilter: { _ in },
            attachmentThreads: { holdingFiles }, refresh: {}, actions: actions, interaction: interaction,
            now: { Self.now })
        controller = MailboxViewController(viewModel: list)
        navigation = inNavigation ? UINavigationController(rootViewController: controller) : nil
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        let first = windowed ? min(threads.count, ThreadWindow.firstCount) : threads.count
        await waitUntil { list.rowCount == first }
        show()
    }

    /// Lets the list's reading of its store go on until `condition` holds.
    func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<10_000 where !condition() { await Task.yield() }
        #expect(condition())
    }

    /// Out of a window UIKit doesn't run the update that shows the view model's rows and pick; runs it as it would,
    /// then lays the rows out.
    func show() {
        controller.updateProperties()
        controller.collectionView.layoutIfNeeded()
    }

    /// Scrolls so the row `index` leads the screen.
    func scroll(to index: Int) throws {
        let indexPath = try #require(controller.dataSource.indexPath(for: Self.ids[index]))
        controller.collectionView.scrollToItem(at: indexPath, at: .top, animated: false)
        controller.collectionView.layoutIfNeeded()
    }

    /// How far the row `id` is below the top of the list's view, to the nearest point.
    func top(of id: ThreadSummary.ID) throws -> CGFloat {
        let collectionView: UICollectionView = controller.collectionView
        collectionView.layoutIfNeeded()
        let indexPath = try #require(controller.dataSource.indexPath(for: id))
        let frame = try #require(collectionView.layoutAttributesForItem(at: indexPath)?.frame)
        return (frame.minY - collectionView.contentOffset.y).rounded()
    }

    /// The rows the collection view was told to select.
    var selected: Set<ThreadSummary.ID> {
        Set(
            (controller.collectionView.indexPathsForSelectedItems ?? []).compactMap(
                controller.dataSource.itemIdentifier))
    }

    /// The rows on screen.
    var visible: Set<ThreadSummary.ID> {
        Set(controller.collectionView.indexPathsForVisibleItems.compactMap(controller.dataSource.itemIdentifier))
    }

    /// The rows on screen that show as picked.
    var shownAsPicked: Set<ThreadSummary.ID> {
        let collectionView: UICollectionView = controller.collectionView
        return Set(
            collectionView.indexPathsForVisibleItems
                .filter { collectionView.cellForItem(at: $0)?.isSelected == true }
                .compactMap(controller.dataSource.itemIdentifier))
    }

    /// Taps the row `id` as a finger does: the collection view selects or deselects it, then says so.
    func tap(_ id: ThreadSummary.ID) throws {
        let collectionView = try #require(controller.collectionView)
        let indexPath = try #require(controller.dataSource.indexPath(for: id))
        if collectionView.indexPathsForSelectedItems?.contains(indexPath) == true {
            collectionView.deselectItem(at: indexPath, animated: false)
            controller.collectionView(collectionView, didDeselectItemAt: indexPath)
        } else {
            collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
            controller.collectionView(collectionView, didSelectItemAt: indexPath)
        }
        show()
    }

    // MARK: Select mode

    /// Taps Select.
    func select() {
        controller.setEditing(true, animated: false)
        show()
    }

    /// Taps Done.
    func done() {
        controller.setEditing(false, animated: false)
        show()
    }

    /// What the button that picks every row or none says: Select All or Deselect All.
    var selectAllTitle: String? { controller.navigationItem.leftBarButtonItem?.title }

    /// Taps Select All or Deselect All, whichever shows, and waits for the store to list every thread.
    func tapSelectAll() async throws {
        let action = try #require(controller.navigationItem.leftBarButtonItem?.primaryAction)
        action.performWithSender(nil, target: nil)
        await controller.everyThreadWait?.value
        show()
    }

    /// Picks every row as its window does: Select All in Select mode on touch, ⌘A in a desktop window.
    func pickEveryRow() async throws {
        switch list.interaction {
        case .touch:
            select()
            try await tapSelectAll()
        case .desktop:
            controller.selectAll(nil)
            await controller.everyThreadWait?.value
            show()
        }
    }
}
