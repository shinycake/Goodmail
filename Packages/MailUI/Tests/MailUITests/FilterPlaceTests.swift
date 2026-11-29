import Foundation
import MailCore
import Testing
import UIKit

@testable import MailUI

/// A filter is another view of the same list, so turning one on or off keeps the reader's place: the row they are on,
/// or the topmost row on screen that is still listed, stays where it was. The list goes to its top only when the filter
/// lists none of the rows on screen.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct FilterPlaceTests {
    private let ids = ShownMailbox.ids
    /// Every third thread is unread.
    private let everyThird = ShownMailbox.threads { $0.isMultiple(of: 3) }

    private func offset(of mailbox: ShownMailbox) -> CGFloat { mailbox.controller.collectionView.contentOffset.y }

    /// The offset at which the list shows its first row under the bars above it.
    private func top(of mailbox: ShownMailbox) -> CGFloat {
        -mailbox.controller.collectionView.adjustedContentInset.top
    }

    @Test(arguments: [InteractionStyle.desktop, .touch])
    func theRowBeingReadStaysWhereItWasAsAFilterGoesOnAndOff(interaction: InteractionStyle) async throws {
        let mailbox = await ShownMailbox(everyThird, interaction: interaction)
        try mailbox.scroll(to: 150)
        // Read, so the filter keeps it, and a few rows down the screen.
        let read = ids[154]
        mailbox.list.markReading(read)
        mailbox.show()
        let before = try mailbox.top(of: read)
        #expect(before > 100, "below the top row")

        mailbox.controller.setFilter(.on([.unread]))
        mailbox.show()
        #expect(mailbox.list.rowCount < ids.count)
        #expect(try mailbox.top(of: read) == before)

        mailbox.controller.setFilter(.none)
        mailbox.show()
        #expect(mailbox.list.rows == ids)
        #expect(try mailbox.top(of: read) == before)
    }

    @Test func withNothingReadTheTopmostRowStillListedStaysWhereItWas() async throws {
        let mailbox = await ShownMailbox(everyThird)
        // Row 152 leads the screen and is read, so the Unread filter hides it. Row 153 is the first it keeps.
        try mailbox.scroll(to: 152)
        let kept = ids[153]
        let before = try mailbox.top(of: kept)
        #expect(before > 0, "a row down from the top")

        mailbox.controller.setFilter(.on([.unread]))
        mailbox.show()
        #expect(mailbox.list.rows == ids.enumerated().filter { $0.offset.isMultiple(of: 3) }.map(\.element))
        #expect(try mailbox.top(of: kept) == before)

        // Off again, the row that leads the screen stays where it is.
        try mailbox.scroll(to: 153)
        let led = try mailbox.top(of: kept)
        mailbox.controller.setFilter(.none)
        mailbox.show()
        #expect(mailbox.list.rows == ids)
        #expect(try mailbox.top(of: kept) == led)
    }

    @Test func aMailboxReadAWindowAtATimeKeepsThePlaceToo() async throws {
        let mailbox = await ShownMailbox(everyThird, windowed: true)
        // Row 61 leads the screen and is read. Row 63 is the first the Unread filter keeps.
        try mailbox.scroll(to: 61)
        let kept = ids[63]
        let before = try mailbox.top(of: kept)

        // The filter shows what it admits of the newest 200 at once, and of the whole mailbox once the store lists it.
        mailbox.controller.setFilter(.on([.unread]))
        await mailbox.waitUntil { mailbox.list.rowCount == 100 }
        mailbox.show()
        #expect(try mailbox.top(of: kept) == before)

        // Off, the row that leads the screen stays, at once and after the store lists the window the list goes back to.
        try mailbox.scroll(to: 63)
        let led = try mailbox.top(of: kept)
        mailbox.controller.setFilter(.none)
        mailbox.show()
        #expect(try mailbox.top(of: kept) == led)
        await mailbox.waitUntil { mailbox.list.listing.hasAnswered }
        mailbox.show()
        #expect(mailbox.list.rowCount >= 200)
        #expect(try mailbox.top(of: kept) == led)
    }

    @Test func thePickInSelectModeStaysWhereItWas() async throws {
        let mailbox = await ShownMailbox(everyThird)
        try mailbox.scroll(to: 150)
        mailbox.controller.setEditing(true, animated: false)
        mailbox.list.tapped(ids[156], picked: true)
        mailbox.show()
        let before = try mailbox.top(of: ids[156])

        mailbox.controller.setFilter(.on([.unread]))
        mailbox.show()
        #expect(try mailbox.top(of: ids[156]) == before)
        #expect(mailbox.list.selectedIDs == [ids[156]])
    }

    @Test func underBarsTheRowStaysWhereItWasAndTheTopIsUnderThem() async throws {
        let mailbox = await ShownMailbox(everyThird)
        mailbox.controller.collectionView.contentInset = UIEdgeInsets(top: 120, left: 0, bottom: 80, right: 0)
        try mailbox.scroll(to: 152)
        let before = try mailbox.top(of: ids[153])
        #expect(before > 120, "below the bar, a row down")

        mailbox.controller.setFilter(.on([.unread]))
        mailbox.show()
        #expect(try mailbox.top(of: ids[153]) == before)

        // Starred admits none of them, so no row on screen is left to keep.
        mailbox.controller.setFilter(.on([.starred]))
        mailbox.show()
        #expect(offset(of: mailbox) == -120)
    }

    @Test func aFilterThatHidesEveryRowOnScreenGoesToTheTop() async throws {
        // Only the first rows are unread, far above the screen.
        let mailbox = await ShownMailbox(ShownMailbox.threads { $0 < 5 })
        try mailbox.scroll(to: 150)
        #expect(offset(of: mailbox) > 1_000)

        mailbox.controller.setFilter(.on([.unread]))
        mailbox.show()
        #expect(mailbox.list.rows == Array(ids.prefix(5)))
        #expect(offset(of: mailbox) == top(of: mailbox))
    }

    @Test func aFilterThatLeavesTooFewRowsToScrollRestsAtTheTop() async throws {
        // The last row is unread and on screen at the bottom; the filter leaves four rows.
        let mailbox = await ShownMailbox(ShownMailbox.threads { $0 == 299 || $0 < 3 })
        try mailbox.scroll(to: 290)
        mailbox.controller.setFilter(.on([.unread]))
        mailbox.show()
        #expect(mailbox.list.rowCount == 4)
        #expect(offset(of: mailbox) == top(of: mailbox))
    }

    @Test func aRowKeptAtTheEndOfAShorterListStopsWhereTheListEnds() async throws {
        // The last row leads the screen's rows that stay, with too few rows after it to hold it that high.
        let mailbox = await ShownMailbox(ShownMailbox.threads { $0 < 100 || $0 == 292 })
        mailbox.controller.collectionView.contentInset.bottom = 60
        try mailbox.scroll(to: 290)
        #expect(try mailbox.top(of: ids[292]) < 400, "in the upper half")

        mailbox.controller.setFilter(.on([.unread]))
        mailbox.show()
        #expect(mailbox.list.rowCount == 101)
        let collectionView: UICollectionView = mailbox.controller.collectionView
        let end = collectionView.contentSize.height + 60 - collectionView.bounds.height
        #expect(offset(of: mailbox).rounded() == end.rounded())
        #expect(mailbox.visible.contains(ids[292]))
    }

    @Test func withAttachmentsStartsFromTheTopOnceTheStoreSaysWhichHoldFiles() async throws {
        let mailbox = await ShownMailbox(everyThird)
        try mailbox.scroll(to: 150)

        // Nothing is listed until the store answers, so no row on screen is kept.
        mailbox.controller.setFilter(.on([.withAttachments]))
        mailbox.show()
        #expect(mailbox.list.rowCount == 0)
        mailbox.attachments.yield(Set(ids.suffix(200)))
        await mailbox.waitUntil { mailbox.list.rowCount == 200 }
        mailbox.show()
        #expect(offset(of: mailbox) == top(of: mailbox))

        // Off, its rows are all still listed, so the one that leads stays.
        try mailbox.scroll(to: 180)
        let before = try mailbox.top(of: ids[180])
        mailbox.controller.setFilter(.none)
        mailbox.show()
        #expect(mailbox.list.rows == ids)
        #expect(try mailbox.top(of: ids[180]) == before)
    }

    @Test func aFilterChosenWhileRowsAreLeavingGoesToTheTop() async throws {
        let mailbox = await ShownMailbox(everyThird)
        try mailbox.scroll(to: 150)
        // Rows fly into a box only in a window; the list holds still meanwhile, which is what matters here.
        mailbox.controller.listMotion = .stowing([ids[151]])

        mailbox.controller.setFilter(.on([.unread]))
        #expect(offset(of: mailbox) == top(of: mailbox))
    }
}
