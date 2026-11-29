import Foundation
import MailCore
import Testing
import UIKit

@testable import MailUI

/// The row of the open conversation while touch browses. The view model says which row it is, from the tap on, and
/// the rows show it as they show a pick (`showPick`).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct OpenRowTests {
    private let ids = ShownMailbox.ids

    @Test func aTapWhileBrowsingShowsTheRowAsOpen() async throws {
        let mailbox = await ShownMailbox(inNavigation: true)
        try mailbox.tap(ids[2])
        #expect(mailbox.shownAsPicked == [ids[2]])

        try mailbox.tap(ids[4])
        #expect(mailbox.shownAsPicked == [ids[4]])
    }

    @Test func theOpenRowStillShowsAfterItScrollsAwayAndBack() async throws {
        let mailbox = await ShownMailbox(inNavigation: true)
        try mailbox.tap(ids[2])
        try mailbox.scroll(to: 100)
        #expect(mailbox.shownAsPicked.isEmpty)
        try mailbox.scroll(to: 0)
        #expect(mailbox.shownAsPicked == [ids[2]])
    }

    /// Search results sit outside the navigation stack and never see the reader close, so a tap marks none of them.
    /// The window marks the one it goes on to read (`mark(reading:)`).
    @Test func aTapOnASearchResultMarksNoRowOfItsOwn() async throws {
        let results = await ShownMailbox()
        try results.tap(ids[2])
        #expect(results.shownAsPicked.isEmpty)
        try results.scroll(to: 100)
        try results.scroll(to: 0)
        #expect(results.shownAsPicked.isEmpty)
    }

    /// Out of a split view the list stands alone, as in a narrow window.
    @Test func theRowIsLeftAsTheReaderComesBackToTheListInANarrowWindow() async throws {
        let mailbox = await ShownMailbox(inNavigation: true)
        try mailbox.tap(ids[2])

        mailbox.controller.viewWillAppear(false)
        mailbox.show()
        #expect(mailbox.shownAsPicked.isEmpty)
        try mailbox.scroll(to: 100)
        try mailbox.scroll(to: 0)
        #expect(mailbox.shownAsPicked.isEmpty, "the row doesn't come back marked as it scrolls in")
    }

    /// Empty Trash ends Select mode once it is done, which Done may have ended already.
    @Test func endingSelectModeWhenItIsOffKeepsTheOpenRow() async throws {
        let mailbox = await ShownMailbox(inNavigation: true)
        try mailbox.tap(ids[2])

        mailbox.controller.setEditing(false, animated: false)
        #expect(mailbox.selected == [ids[2]], "before the list's next update, too")
        mailbox.show()
        #expect(mailbox.shownAsPicked == [ids[2]])
    }

    // MARK: The window says which conversation is read

    @Test func theRowTheWindowSaysIsReadComesIntoViewAndShowsAsOpen() async throws {
        let mailbox = await ShownMailbox(inNavigation: true)
        mailbox.controller.mark(reading: ids[200])
        mailbox.show()
        #expect(mailbox.visible.contains(ids[200]))
        #expect(mailbox.shownAsPicked == [ids[200]])

        mailbox.controller.mark(reading: nil)
        mailbox.show()
        #expect(mailbox.shownAsPicked.isEmpty)
    }

    @Test func selectModeKeepsItsPickWhateverTheWindowReads() async throws {
        let mailbox = await ShownMailbox()
        mailbox.select()
        try mailbox.tap(ids[1])

        mailbox.controller.mark(reading: ids[3])
        mailbox.show()
        #expect(mailbox.list.selectedIDs == [ids[1]])
        #expect(mailbox.shownAsPicked == [ids[1]])
    }
}
