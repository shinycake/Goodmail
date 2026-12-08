import Foundation
import MailCore
import Testing
import UIKit

@testable import MailUI

/// The view model holds the pick, in a desktop window and in Select mode on touch, and the rows show it: those on
/// screen, and each row as it scrolls in (`showPick`). The collection view is never told to select a whole mailbox,
/// which took it half a minute for 50,000 rows.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PickMirrorTests {
    private let ids = ShownMailbox.ids

    @Test(arguments: [InteractionStyle.desktop, .touch])
    func everyRowPickedShowsOnTheRowsOnScreen(interaction: InteractionStyle) async throws {
        let mailbox = await ShownMailbox(interaction: interaction)
        try await mailbox.pickEveryRow()
        #expect(mailbox.list.selectedIDs == ids)
        let onScreen = mailbox.visible
        #expect(!onScreen.isEmpty && onScreen.count < ids.count)
        #expect(mailbox.shownAsPicked == onScreen)
        // What made Select All slow: the collection view told to select every row of the mailbox.
        #expect(mailbox.selected == onScreen, "the collection view isn't told to select the rows off screen")
    }

    @Test(arguments: [InteractionStyle.desktop, .touch])
    func aPickedRowShowsAsPickedOnceItScrollsIn(interaction: InteractionStyle) async throws {
        let mailbox = await ShownMailbox(interaction: interaction)
        let far = ids[200]
        switch interaction {
        case .desktop:
            mailbox.list.click(ids[0], .plain)
            mailbox.list.click(far, .toggle)
        case .touch:
            mailbox.select()
            mailbox.list.pick(only: [ids[0], far])
        }
        mailbox.show()
        #expect(mailbox.shownAsPicked == [ids[0]], "the far row isn't on screen yet")

        try mailbox.scroll(to: 198)
        #expect(mailbox.shownAsPicked == [far])
    }

    @Test(arguments: [InteractionStyle.desktop, .touch])
    func aRowUnpickedWhileOffScreenShowsUnpickedOnceItScrollsIn(interaction: InteractionStyle) async throws {
        let mailbox = await ShownMailbox(interaction: interaction)
        try await mailbox.pickEveryRow()
        // Rows past the screen's end showed as picked before the list scrolled back.
        try mailbox.scroll(to: 6)
        try mailbox.scroll(to: 0)
        switch interaction {
        case .desktop: mailbox.list.dropSelection()
        case .touch: try await mailbox.tapSelectAll()
        }
        mailbox.show()
        let kept: Set<ThreadSummary.ID> = interaction == .desktop ? [ids[0]] : []
        #expect(mailbox.shownAsPicked == kept)

        for row in [4, 8, 12, 16] {
            try mailbox.scroll(to: row)
            #expect(mailbox.shownAsPicked == kept.intersection(mailbox.visible), "scrolled to row \(row)")
        }
    }

    @Test func aTapInSelectModeChangesOneRowAndKeepsThePickOffScreen() async throws {
        let mailbox = await ShownMailbox()
        let (controller, list) = (mailbox.controller, mailbox.list)
        try await mailbox.pickEveryRow()
        #expect(controller.title == "300 Selected")

        try mailbox.tap(ids[1])
        #expect(list.selectedIDs == ids.filter { $0 != ids[1] }, "the rows off screen stay picked")
        #expect(controller.title == "299 Selected")
        #expect(mailbox.selectAllTitle == "Select All")
        try mailbox.tap(ids[1])
        #expect(list.selectedIDs == ids)
        #expect(controller.title == "300 Selected")
        #expect(mailbox.selectAllTitle == "Deselect All")
    }

    /// A long mailbox lists its newest threads until Select All asks for every one (ADR-046).
    @Test func selectAllPicksEveryThreadOfAMailboxListedAWindowAtATime() async throws {
        let mailbox = await ShownMailbox(windowed: true)
        let controller = mailbox.controller
        mailbox.select()
        #expect(mailbox.selectAllTitle == "Select All")
        #expect(mailbox.shownAsPicked.isEmpty)

        try await mailbox.tapSelectAll()
        #expect(mailbox.list.selectedIDs == ids, "the threads past the window too")
        #expect(controller.title == "300 Selected")
        #expect(mailbox.selectAllTitle == "Deselect All")
        #expect(mailbox.shownAsPicked == mailbox.visible)

        try await mailbox.tapSelectAll()
        #expect(mailbox.list.selectedIDs.isEmpty)
        #expect(controller.title == mailbox.list.title)
        #expect(mailbox.selectAllTitle == "Select All")
        #expect(mailbox.shownAsPicked.isEmpty)
    }

    @Test func selectModeBeginsWithNothingPickedWhicheverRowWasOpen() async throws {
        let mailbox = await ShownMailbox()
        // A conversation is open beside the list, as on iPad.
        mailbox.list.tappedOpen(ids[2])
        mailbox.show()
        #expect(mailbox.shownAsPicked == [ids[2]])

        mailbox.select()
        #expect(mailbox.list.selectedIDs.isEmpty, "the row that was open isn't picked along")
        #expect(mailbox.shownAsPicked.isEmpty)
    }

    @Test func selectModeEndsWithNothingPicked() async throws {
        let mailbox = await ShownMailbox()
        mailbox.select()
        try mailbox.tap(ids[1])
        #expect(mailbox.shownAsPicked == [ids[1]])

        mailbox.done()
        #expect(mailbox.list.selectedIDs.isEmpty)
        #expect(mailbox.shownAsPicked.isEmpty)
    }

    @Test func selectModeKeepsItsPickWhenTheListComesBackOnScreen() async throws {
        let mailbox = await ShownMailbox()
        mailbox.select()
        try mailbox.tap(ids[1])
        try mailbox.tap(ids[3])

        mailbox.controller.viewWillAppear(false)
        mailbox.show()
        #expect(mailbox.list.selectedIDs == [ids[1], ids[3]])
        #expect(mailbox.shownAsPicked == [ids[1], ids[3]])
    }

    @Test func aDesktopPickThatShrinksShowsOnTheRowsLeft() async throws {
        let mailbox = await ShownMailbox(interaction: .desktop)
        let list = mailbox.list
        try await mailbox.pickEveryRow()
        list.click(ids[1], .toggle)
        mailbox.show()
        #expect(mailbox.shownAsPicked == mailbox.visible.subtracting([ids[1]]))
        list.click(ids[4], .plain)
        mailbox.show()
        #expect(mailbox.shownAsPicked == [ids[4]])
    }

    @Test func desktopSelectModeShowsCheckmarksToolbarAndSelectAll() async throws {
        let actions = MailActions(commands: MailCommands(store: NoStore(), replay: { _ in }))
        let mailbox = await ShownMailbox(interaction: .desktop, actions: actions)
        let controller = mailbox.controller

        #expect(controller.browsingTrailingItems.contains { $0 === controller.select.item })
        let toolbar = try #require(controller.selectionToolbar)
        #expect(toolbar.isHidden)
        #expect(controller.additionalSafeAreaInsets.bottom == 0)

        controller.setEditing(true, animated: false)
        mailbox.show()
        #expect(controller.isEditing)
        #expect(controller.collectionView.isEditing)
        #expect(!toolbar.isHidden)
        #expect(controller.additionalSafeAreaInsets.bottom > 0)
        #expect(toolbar.items?.isEmpty == false)
        #expect(mailbox.selectAllTitle == "Select All")

        // A plain click checks its row and keeps the others, as a tap does. The collection view never picks itself:
        // on the Mac its own click would pick that row alone.
        let first = try #require(controller.dataSource.indexPath(for: ids[0]))
        #expect(!controller.collectionView(controller.collectionView, shouldSelectItemAt: first))
        controller.click(ids[0], .plain)
        controller.click(ids[2], .plain)
        controller.click(ids[4], .plain)
        mailbox.show()
        #expect(mailbox.list.selectedIDs == [ids[0], ids[2], ids[4]])
        #expect(mailbox.shownAsPicked == [ids[0], ids[2], ids[4]])

        controller.click(ids[4], .plain)
        mailbox.show()
        #expect(mailbox.list.selectedIDs == [ids[0], ids[2]])
        #expect(controller.title == "2 Selected")
        #expect(mailbox.shownAsPicked == [ids[0], ids[2]])

        try await mailbox.tapSelectAll()
        #expect(mailbox.list.selectedIDs == ids)
        #expect(controller.title == "300 Selected")
        #expect(mailbox.selectAllTitle == "Deselect All")

        mailbox.done()
        #expect(!controller.isEditing)
        #expect(!controller.collectionView.isEditing)
        #expect(toolbar.isHidden)
        #expect(controller.additionalSafeAreaInsets.bottom == 0)
        #expect(mailbox.list.selectedIDs.isEmpty)
    }

    @Test func desktopModifierClickAndSelectAllEnterSelectMode() async throws {
        let actions = MailActions(commands: MailCommands(store: NoStore(), replay: { _ in }))
        let mailbox = await ShownMailbox(interaction: .desktop, actions: actions)
        let controller = mailbox.controller

        controller.click(ids[0], .plain)
        #expect(!controller.isEditing)
        #expect(mailbox.list.selection == .reading(ids[0]))

        controller.click(ids[2], .toggle)
        mailbox.show()
        #expect(controller.isEditing)
        #expect(controller.collectionView.isEditing)
        #expect(mailbox.list.selectedIDs == [ids[0], ids[2]])
        #expect(controller.title == "2 Selected")

        controller.setEditing(false, animated: false)
        mailbox.show()
        #expect(!controller.isEditing)

        controller.selectAll(nil)
        await controller.everyThreadWait?.value
        mailbox.show()
        #expect(controller.isEditing)
        #expect(mailbox.list.selectedIDs == ids)
        #expect(controller.title == "300 Selected")
    }
}
