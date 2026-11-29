import CoreGraphics
import MailCore
import Testing

@testable import MailUI

/// The reader's place in a list, which another view of the same rows, as a filter makes, puts them back at: the row
/// they are on when it is on screen, otherwise the topmost row on screen that is still listed.
struct ListPlaceTests {
    private static func row(_ name: String) -> ThreadSummary.ID {
        ThreadSummary.ID(accountID: AccountID(rawValue: "a"), threadID: name)
    }

    private let a = row("a"), b = row("b"), c = row("c"), d = row("d")
    /// Four rows on screen, 80 points each, the first half scrolled off the top.
    private var onScreen: [ListPlace.Anchor] {
        [a, b, c, d].enumerated().map { ListPlace.Anchor(row: $1, top: CGFloat($0) * 80 - 40) }
    }

    @Test func theRowTheReaderIsOnIsKeptBeforeTheRowsAboveIt() {
        let place = ListPlace(onScreen: onScreen, from: 0, picked: [c])
        #expect(place.anchor { _ in true } == ListPlace.Anchor(row: c, top: 120))
    }

    @Test func theTopmostPickedRowOnScreenIsKeptOfSeveral() {
        let place = ListPlace(onScreen: onScreen, from: 0, picked: [d, b, Self.row("off screen")])
        #expect(place.anchor { _ in true }?.row == b)
        #expect(place.anchor { $0 != b }?.row == d, "the next picked row once the first is hidden")
    }

    @Test func withNothingPickedTheTopmostWholeRowStillListedIsKept() {
        let place = ListPlace(onScreen: onScreen, from: 0, picked: [])
        #expect(
            place.anchor { _ in true } == ListPlace.Anchor(row: b, top: 40), "the first row the top edge leaves whole")
        #expect(place.anchor { [c, d].contains($0) }?.row == c)
    }

    @Test func theRowTheTopEdgeCutsIsKeptOnlyWhenNoOtherIs() {
        let place = ListPlace(onScreen: onScreen, from: 0, picked: [])
        #expect(place.anchor { $0 == a }?.row == a)
        // Under a bar 100 points tall, the second row is cut too, and the one nearer the edge comes first.
        let underBar = ListPlace(onScreen: onScreen, from: 100, picked: [])
        #expect(underBar.anchor { _ in true }?.row == c)
        #expect(underBar.anchor { [a, b].contains($0) }?.row == b)
    }

    @Test func aRowRestingAHairAboveTheEdgeCountsAsWhole() {
        let rows = [ListPlace.Anchor(row: a, top: -0.3), ListPlace.Anchor(row: b, top: 79.7)]
        #expect(ListPlace(onScreen: rows, from: 0, picked: []).anchor { _ in true }?.row == a)
    }

    @Test func aPickedRowThatIsHiddenGivesWayToTheRowsFromTheTop() {
        let place = ListPlace(onScreen: onScreen, from: 0, picked: [c])
        #expect(place.anchor { $0 != c }?.row == b)
    }

    @Test func theRowsCountFromTheTopHoweverTheyAreGiven() {
        let place = ListPlace(onScreen: onScreen.reversed(), from: 0, picked: [])
        #expect(place.anchor { _ in true }?.row == b)
    }

    @Test func noRowIsKeptWhenEveryRowOnScreenIsHidden() {
        #expect(ListPlace(onScreen: onScreen, from: 0, picked: [c]).anchor { _ in false } == nil)
        #expect(ListPlace(onScreen: [], from: 0, picked: [c]).anchor { _ in true } == nil)
    }

    @Test func theListScrollsToPutTheRowBackWhereItWas() {
        let anchor = ListPlace.Anchor(row: c, top: 120)
        #expect(anchor.offset(forRowAt: 4_000, within: -100...10_000) == 3_880)
        #expect(anchor.offset(forRowAt: 120, within: 0...10_000) == 0)
    }

    @Test func theListScrollsNoFurtherThanItCanRest() {
        let anchor = ListPlace.Anchor(row: c, top: 120)
        #expect(anchor.offset(forRowAt: 40, within: -100...10_000) == -80)
        #expect(anchor.offset(forRowAt: 40, within: 0...10_000) == 0, "not past the top")
        #expect(anchor.offset(forRowAt: 4_000, within: -100...900) == 900, "not past the end")
        #expect(anchor.offset(forRowAt: 4_000, within: -100...(-100)) == -100, "a list too short to scroll stays put")
    }
}
