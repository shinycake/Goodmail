import Foundation
import MailCore
import Observation
import Synchronization
import Testing
import UIKit

@testable import MailUI

/// A row of the mailboxes list is known by where it leads. What it says, as its unread count, changes under it: the
/// row stays in the list, selected as it was, and is drawn again. How mail is coming in is the footer's alone.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SidebarContentTests {
    private let home = Account(id: AccountID(rawValue: "h"), email: "home@example.com", color: .teal, service: .gmail)
    private var clients: Mailbox { Mailbox(labelID: "Label_9", accountID: home.id) }
    private var big: Mailbox { Mailbox(labelID: "Label_10", accountID: home.id) }

    private func directory(unread: [Mailbox: Int], labels: [(Mailbox, String)]? = nil) -> MailboxDirectory {
        MailboxDirectory(
            labels: (labels ?? [(clients, "Clients"), (big, "Clients/Big")]).map {
                MailboxDirectory.Label(mailbox: $0.0, name: $0.1, color: nil)
            },
            unreadCounts: unread)
    }

    /// The model once it has taken `directory`.
    private func model(
        _ directory: @escaping () -> MailboxDirectory, style: MailboxesViewController.Style = .sidebar
    ) async -> MailboxesViewModel {
        let defaults = UserDefaults(suiteName: "SidebarContentTests-\(UUID().uuidString)")!
        let viewModel = MailboxesViewModel(
            accounts: [home],
            directory: {
                AsyncThrowingStream {
                    $0.yield(directory())
                    $0.finish()
                }
            }, style: style, foldedSections: FoldedSections(defaults: defaults))
        await viewModel.observe()
        return viewModel
    }

    private func content(unread: [Mailbox: Int], labels: [(Mailbox, String)]? = nil) async -> SidebarContent {
        let directory = directory(unread: unread, labels: labels)
        let viewModel = await model { directory }
        return SidebarContent(viewModel.groups)
    }

    // MARK: - What is drawn again

    @Test func aMailboxWhoseCountChangedIsDrawnAgain() async {
        let before = await content(unread: [.inbox: 3])
        let after = await content(unread: [.inbox: 4])
        #expect(after.changed(since: before) == [.mailbox(.mailbox(.inbox)), .header(.mailboxes)])
        #expect(after.items[.mailbox(.inbox)]?.count == 4)
    }

    @Test func rowsThatSayTheSameAreLeftAlone() async {
        let before = await content(unread: [.inbox: 3, clients: 1])
        let after = await content(unread: [.inbox: 3, clients: 1])
        #expect(after.changed(since: before).isEmpty)
    }

    @Test func aNestedLabelsCountRedrawsTheRowsItIsCountedIn() async {
        let before = await content(unread: [big: 1])
        let after = await content(unread: [big: 2])
        #expect(
            after.changed(since: before) == [.mailbox(.mailbox(big)), .mailbox(.mailbox(clients)), .header(.labels)],
            "its own row, the label it is nested in, which counts it while folded, and the section's header")
    }

    @Test func aRowThatComesInIsDrawnOnceAsItDoes() async {
        let before = await content(unread: [:], labels: [(clients, "Clients")])
        let after = await content(unread: [:])
        #expect(after.items[.mailbox(big)] != nil)
        #expect(
            after.changed(since: before) == [.mailbox(.mailbox(clients))],
            "only the label that now folds, not the one new to the list")
        #expect(before.changed(since: SidebarContent()).isEmpty, "as none of the first rows are")
    }

    // MARK: - The list

    @Test(arguments: [MailboxesViewController.Style.sidebar, .list])
    func aNewUnreadCountKeepsEveryRowInTheList(style: MailboxesViewController.Style) async throws {
        var unread: [Mailbox: Int] = [.inbox: 3, clients: 1]
        let viewModel = await model({ directory(unread: unread) }, style: style)
        let sidebar = MailboxesViewController(viewModel: viewModel)
        sidebar.loadViewIfNeeded()
        sidebar.updateProperties()
        let rows = sidebar.dataSource.snapshot().itemIdentifiers
        #expect(rows.contains(.mailbox(.mailbox(.inbox))))
        #expect(sidebar.content.items[.mailbox(.inbox)]?.count == 3)

        unread = [.inbox: 4, clients: 0, big: 2]
        await viewModel.observe()
        sidebar.updateProperties()

        #expect(sidebar.dataSource.snapshot().itemIdentifiers == rows, "the same rows, saying something else")
        #expect(sidebar.content.items[.mailbox(.inbox)]?.count == 4)
        #expect(sidebar.content.items[.mailbox(clients)]?.nestedCount == 2)
    }

    @Test func theShownMailboxStaysSelectedAsItsCountChanges() async throws {
        var unread: [Mailbox: Int] = [clients: 1]
        let viewModel = await model { directory(unread: unread) }
        let sidebar = MailboxesViewController(viewModel: viewModel)
        sidebar.loadViewIfNeeded()
        sidebar.updateProperties()
        sidebar.selected = .mailbox(clients)
        let selected = try #require(sidebar.dataSource.indexPath(for: .mailbox(.mailbox(clients))))
        #expect(sidebar.collectionView.indexPathsForSelectedItems == [selected])

        unread = [clients: 2]
        await viewModel.observe()
        sidebar.updateProperties()

        #expect(sidebar.collectionView.indexPathsForSelectedItems == [selected])
    }

    /// A count changed is drawn by asking the row's cell to draw itself again, with no change to the list: the cell
    /// has to be there to ask, and has to read what the row says now when it does.
    @Test func aNewCountShowsInTheRowOnScreen() async throws {
        var unread: [Mailbox: Int] = [.inbox: 3]
        // The list of mailboxes says a count in its row's own words, where a test can read it.
        let viewModel = await model({ directory(unread: unread) }, style: .list)
        let sidebar = MailboxesViewController(viewModel: viewModel)
        sidebar.loadViewIfNeeded()
        sidebar.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        sidebar.updateProperties()
        sidebar.view.layoutIfNeeded()
        let inbox = try #require(sidebar.dataSource.indexPath(for: .mailbox(.mailbox(.inbox))))
        let row = try #require(sidebar.collectionView.cellForItem(at: inbox), "laid out, the row has its cell")
        #expect((row.contentConfiguration as? UIListContentConfiguration)?.secondaryText == "3")

        unread = [.inbox: 4]
        await viewModel.observe()
        sidebar.updateProperties()
        sidebar.view.layoutIfNeeded()

        #expect(sidebar.collectionView.cellForItem(at: inbox) === row, "the same cell, never taken out of the list")
        #expect((row.contentConfiguration as? UIListContentConfiguration)?.secondaryText == "4")
    }

    @Test func aNewCountLeavesWhatTheReaderFolded() async throws {
        var unread: [Mailbox: Int] = [big: 1]
        let viewModel = await model { directory(unread: unread) }
        let sidebar = MailboxesViewController(viewModel: viewModel)
        sidebar.loadViewIfNeeded()
        sidebar.updateProperties()
        let parent = SidebarRow.mailbox(.mailbox(clients))
        let nested = SidebarRow.mailbox(.mailbox(big))
        sidebar.toggle(parent)
        sidebar.updateProperties()
        #expect(!sidebar.dataSource.snapshot(for: .labels).isExpanded(parent))

        unread = [big: 2]
        await viewModel.observe()
        sidebar.updateProperties()

        let labels = sidebar.dataSource.snapshot(for: .labels)
        #expect(!labels.isExpanded(parent), "still folded")
        #expect(labels.parent(of: nested) == parent, "with its label still nested in it")
        #expect(!sidebar.dataSource.snapshot().itemIdentifiers.contains(nested), "and out of sight")
        #expect(sidebar.content.items[.mailbox(clients)]?.nestedCount == 2, "counting it while folded")
    }

    // MARK: - The footer

    private func footerSource(_ board: AccountHealthBoard) -> SyncFooterSource {
        SyncFooterSource(health: board, accounts: [home], fix: { _ in })
    }

    /// What the footer's line reads, empty while it says nothing; `nil` for a footer with no line.
    private func line(of footer: SidebarFooterView) -> String? {
        var views: [UIView] = [footer]
        while let view = views.popLast() {
            if view.accessibilityIdentifier == "sidebar.syncStatus", let button = view as? UIButton {
                return button.configuration?.attributedTitle.map { String($0.characters) } ?? ""
            }
            views += view.subviews
        }
        return nil
    }

    @Test func theFooterFollowsHowMailIsComingInByItself() {
        let board = AccountHealthBoard()
        let footer = SidebarFooterView(source: footerSource(board), newLabel: nil)
        #expect(line(of: footer) == "")

        // What the footer reads, as UIKit tracks it to call `updateProperties` again.
        let invalidated = Mutex(false)
        withObservationTracking {
            footer.updateProperties()
        } onChange: {
            invalidated.withLock { $0 = true }
        }
        board.syncStarted()

        #expect(invalidated.withLock { $0 }, "the footer is told to update its line")
        footer.updateProperties()
        #expect(line(of: footer) == "Checking for mail…")
    }

    @Test func aSyncStartingAndEndingLeavesTheRowsAlone() async {
        let board = AccountHealthBoard()
        let viewModel = await model { directory(unread: [.inbox: 3]) }
        let sidebar = MailboxesViewController(viewModel: viewModel, syncFooter: footerSource(board))
        sidebar.traitOverrides.interactionStyle = .desktop
        sidebar.loadViewIfNeeded()
        sidebar.installFooter()
        guard case .sidebar(footer: .some) = sidebar.chrome else {
            Issue.record("a desktop sidebar wears its footer")
            return
        }

        // What the rows read, as UIKit tracks it to call `updateProperties` again.
        let invalidated = Mutex(false)
        withObservationTracking {
            sidebar.updateProperties()
        } onChange: {
            invalidated.withLock { $0 = true }
        }
        board.syncStarted()
        board.record(.success(()), for: home.id)
        board.syncEnded()

        #expect(!invalidated.withLock { $0 }, "nothing about a sync is the rows' to show")
    }
}
