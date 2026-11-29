import MailCore
import Testing

/// Picking rows with a pointer and keys, as in Apple Mail: a click reads one row, ⌘ adds or removes, ⇧ extends from
/// the anchor, and a row that leaves drops out of the pick. In Select mode on touch, a tap adds a row or takes it away.
struct ListSelectionTests {
    private static func row(_ name: String) -> ThreadSummary.ID {
        ThreadSummary.ID(accountID: AccountID(rawValue: "a"), threadID: name)
    }

    private let a = row("a"), b = row("b"), c = row("c"), d = row("d"), e = row("e")
    private var rows: [ThreadSummary.ID] { [a, b, c, d, e] }

    // MARK: Clicks

    @Test func arrowsFromARowThatLeftMoveFromWhereItWas() {
        // c was clicked in an Unread smart mailbox, and left it once read.
        let left = [a, b, d, e]
        #expect(ListSelection.reading(c).moving(1, extending: false, in: left, trail: rows) == .reading(d))
        #expect(ListSelection.reading(c).moving(-1, extending: false, in: left, trail: rows) == .reading(b))
        #expect(
            ListSelection.reading(e).moving(1, extending: false, in: [a, b], trail: rows) == .reading(e),
            "nothing below stays put rather than jumping to the top")
        #expect(ListSelection.reading(c).moving(1, extending: false, in: left) == .reading(a), "unplaced, the top")
    }

    @Test func aPlainClickReadsTheRow() {
        #expect(ListSelection.none.clicking(b, .plain, in: rows) == .reading(b))
        #expect(ListSelection.reading(a).clicking(b, .plain, in: rows) == .reading(b))
        #expect(ListSelection.several([a, c], anchor: .at(c)).clicking(d, .plain, in: rows) == .reading(d))
    }

    @Test func commandClickAddsARowToTheOneBeingRead() {
        #expect(
            ListSelection.reading(a).clicking(c, .toggle, in: rows) == .several([a, c], anchor: .at(c, keeping: [a])))
        #expect(ListSelection.none.clicking(c, .toggle, in: rows) == .reading(c), "nothing to add to")
        #expect(
            ListSelection.reading(a).clicking(c, .toggle, in: [b, c]) == .reading(c),
            "one still read after its row left isn't picked along, where Delete would take it unseen")
    }

    @Test func commandClickTakesARowAwayAndOneLeftIsRead() {
        #expect(
            ListSelection.several([a, b, c], anchor: .at(c, keeping: [a, b])).clicking(b, .toggle, in: rows)
                == .several([a, c], anchor: .at(c, keeping: [a])))
        #expect(ListSelection.several([a, c], anchor: .at(c)).clicking(c, .toggle, in: rows) == .reading(a))
        #expect(ListSelection.reading(a).clicking(a, .toggle, in: rows) == .none)
    }

    @Test func shiftClickExtendsFromTheAnchorEitherWay() {
        #expect(ListSelection.reading(b).clicking(d, .extend, in: rows) == .several([b, c, d], anchor: .at(b, to: d)))
        #expect(ListSelection.reading(d).clicking(b, .extend, in: rows) == .several([b, c, d], anchor: .at(d, to: b)))
        // A second ⇧-click replaces the range rather than adding to it.
        #expect(
            ListSelection.several([b, c, d], anchor: .at(b, to: d)).clicking(c, .extend, in: rows)
                == .several([b, c], anchor: .at(b, to: c)))
        #expect(
            ListSelection.several([a, e], anchor: .at(e)).clicking(c, .extend, in: rows)
                == .several([c, d, e], anchor: .at(e, to: c)),
            "rows not kept for the anchor, as from Undo, give way to the range")
    }

    /// As in Mail and the Finder: rows picked with ⌘ before the anchor stay picked beside the range ⇧ makes.
    @Test func shiftClickKeepsTheRowsPickedWithCommandBeforeIt() {
        let picked = ListSelection.reading(a).clicking(c, .toggle, in: rows)
        let extended = picked.clicking(e, .extend, in: rows)
        #expect(extended == .several([a, c, d, e], anchor: .at(c, to: e, keeping: [a])))
        #expect(
            extended.clicking(d, .extend, in: rows) == .several([a, c, d], anchor: .at(c, to: d, keeping: [a])),
            "a second ⇧-click replaces only the range")
        #expect(
            extended.clicking(c, .extend, in: rows) == .several([a, c], anchor: .at(c, keeping: [a])),
            "back to the anchor, the rows from before it are still there")
    }

    @Test func shiftArrowsKeepTheRowsPickedWithCommandBeforeThem() {
        let picked = ListSelection.reading(a).clicking(c, .toggle, in: rows)
        let down = picked.moving(1, extending: true, in: rows)
        #expect(down == .several([a, c, d], anchor: .at(c, to: d, keeping: [a])))
        #expect(
            down.moving(1, extending: true, in: rows) == .several([a, c, d, e], anchor: .at(c, to: e, keeping: [a])))
        #expect(down.moving(-1, extending: true, in: rows) == .several([a, c], anchor: .at(c, keeping: [a])))
    }

    @Test func shiftArrowsRunOverRowsPickedBeforeTheAnchor() {
        let picked = ListSelection.reading(b).clicking(d, .toggle, in: rows)
        let up = picked.moving(-1, extending: true, in: rows)
        #expect(up == .several([b, c, d], anchor: .at(d, to: c, keeping: [b])))
        let further = up.moving(-1, extending: true, in: rows)
        #expect(further == .several([b, c, d], anchor: .at(d, to: b, keeping: [b])))
        #expect(
            further.moving(-1, extending: true, in: rows)
                == .several([a, b, c, d], anchor: .at(d, to: a, keeping: [b])))
    }

    @Test func commandClickTakingTheHeadAwayExtendsFromTheAnchorAgain() {
        let extended = ListSelection.reading(b).clicking(d, .extend, in: rows)
        let selection = extended.clicking(d, .toggle, in: rows)
        #expect(selection.ids == [b, c])
        #expect(selection.moving(1, extending: true, in: rows).ids == [b, c])
        #expect(selection.moving(-1, extending: true, in: rows).ids == [a, b, c], "the rest of the range stays")
    }

    @Test func shiftAfterSelectAllKeepsEveryRow() {
        let all = ListSelection.reading(b).selectingAll(in: rows)
        #expect(all.clicking(d, .extend, in: rows).ids == Set(rows))
        #expect(all.moving(1, extending: true, in: rows).ids == Set(rows))
        #expect(all.dropped == .reading(b))
    }

    @Test func shiftArrowsAfterUndoGrowFromTheEndOfWhatCameBack() {
        let back = ListSelection.picking([b, c, d])
        #expect(back.moving(1, extending: true, in: rows).ids == [b, c, d, e])
        #expect(back.moving(-1, extending: true, in: rows).ids == [b, c])
    }

    @Test func commandClickTakingTheAnchorAwayLeavesNoneToExtendFrom() {
        let selection = ListSelection.several([a, c, d], anchor: .at(c, keeping: [a])).clicking(c, .toggle, in: rows)
        #expect(selection == .several([a, d], anchor: nil))
        #expect(selection.clicking(b, .extend, in: rows) == .reading(b))
    }

    @Test func shiftClickWithoutAnAnchorInTheListIsAPlainClick() {
        #expect(ListSelection.none.clicking(c, .extend, in: rows) == .reading(c))
        #expect(ListSelection.reading(Self.row("gone")).clicking(c, .extend, in: rows) == .reading(c))
        #expect(ListSelection.reading(c).clicking(c, .extend, in: rows) == .reading(c))
    }

    // MARK: Arrows

    @Test func arrowsMoveTheRowBeingReadAndStopAtTheEnds() {
        #expect(ListSelection.reading(b).moving(1, extending: false, in: rows) == .reading(c))
        #expect(ListSelection.reading(b).moving(-1, extending: false, in: rows) == .reading(a))
        #expect(ListSelection.reading(a).moving(-1, extending: false, in: rows) == .reading(a))
        #expect(ListSelection.reading(e).moving(1, extending: false, in: rows) == .reading(e))
    }

    @Test func arrowsFromNothingStartAtTheTop() {
        #expect(ListSelection.none.moving(1, extending: false, in: rows) == .reading(a))
        #expect(ListSelection.none.moving(-1, extending: true, in: rows) == .reading(a))
        #expect(ListSelection.none.moving(1, extending: false, in: []) == .none)
    }

    @Test func arrowsLeaveSeveralFromTheirEdge() {
        #expect(ListSelection.several([b, c], anchor: .at(b)).moving(1, extending: false, in: rows) == .reading(d))
        #expect(ListSelection.several([b, c], anchor: .at(b)).moving(-1, extending: false, in: rows) == .reading(a))
    }

    @Test func shiftArrowsGrowAndShrinkFromTheAnchor() {
        let down = ListSelection.reading(b).moving(1, extending: true, in: rows)
        #expect(down == .several([b, c], anchor: .at(b, to: c)))
        let further = down.moving(1, extending: true, in: rows)
        #expect(further == .several([b, c, d], anchor: .at(b, to: d)))
        #expect(further.moving(-1, extending: true, in: rows) == .several([b, c], anchor: .at(b, to: c)))
        #expect(down.moving(-1, extending: true, in: rows) == .reading(b), "back to the anchor alone")
        let up = ListSelection.reading(c).moving(-1, extending: true, in: rows)
        #expect(up == .several([b, c], anchor: .at(c, to: b)))
        #expect(up.moving(-1, extending: true, in: rows) == .several([a, b, c], anchor: .at(c, to: a)))
        #expect(up.moving(1, extending: true, in: rows) == .reading(c))
    }

    // MARK: Select All, Escape and right-click

    @Test func selectAllKeepsTheAnchor() {
        #expect(
            ListSelection.reading(c).selectingAll(in: rows)
                == .several(Set(rows), anchor: .at(c, keeping: [a, b, d, e])))
        #expect(
            ListSelection.none.selectingAll(in: rows) == .several(Set(rows), anchor: .at(a, keeping: [b, c, d, e])))
        #expect(ListSelection.none.selectingAll(in: [b]) == .reading(b))
        #expect(ListSelection.none.selectingAll(in: []) == .none)
    }

    @Test func escapeDropsSeveralBackToTheAnchor() {
        #expect(ListSelection.several([a, b, c], anchor: .at(b)).dropped == .reading(b))
        #expect(ListSelection.several([a, b], anchor: nil).dropped == .none)
        #expect(ListSelection.reading(a).dropped == .reading(a))
    }

    @Test func aMenuOnARowInTheSelectionIsForAllOfIt() {
        let selection = ListSelection.several([b, c], anchor: .at(b))
        #expect(selection.acting(on: c) == [b, c])
        #expect(selection.acting(on: e) == [e])
        #expect(ListSelection.reading(a).acting(on: a) == [a])
        #expect(ListSelection.reading(a).acting(on: b) == [b])
    }

    @Test func idsComeInTheListsOrder() {
        #expect(ListSelection.several([d, a, c], anchor: .at(d)).ids(in: rows) == [a, c, d])
        #expect(ListSelection.reading(b).ids(in: rows) == [b])
        #expect(ListSelection.none.ids(in: rows) == [])
    }

    // MARK: Rows leaving

    @Test func droppingTakesOutTheRowsThatLeftWithoutMoving() {
        #expect(
            ListSelection.reading(b).dropping([b]) == .reading(b),
            "the conversation being read stays read while its row is gone, so it is marked again when it comes back")
        // On touch Select mode stays on with one row or none.
        #expect(ListSelection.several([b, c], anchor: .at(c)).dropping([c, d]) == .several([b], anchor: nil))
        #expect(
            ListSelection.several([a, c, d], anchor: .at(d, keeping: [a, c])).dropping([c])
                == .several([a, d], anchor: .at(d, keeping: [a])),
            "a row picked before the anchor that leaves isn't kept for ⇧ either")
        #expect(
            ListSelection.several([b, c, d], anchor: .at(b, to: d)).dropping([d])
                == .several([b, c], anchor: .at(b, keeping: [c])),
            "once the head leaves, ⇧ goes on from the anchor, keeping the rest of the range")
        #expect(ListSelection.several([b], anchor: nil).dropping([b]) == .several([], anchor: nil))
        #expect(
            ListSelection.several([a, b], anchor: .at(a)).dropping([c]) == .several([a, b], anchor: .at(a)),
            "picked rows not listed yet stay, as Undo's on their way back")
    }

    // MARK: Select mode on touch

    @Test func aTapInSelectModeAddsTheRowOrTakesItAway() {
        let none = ListSelection.several([], anchor: nil)
        #expect(none.tapping(b, picked: true) == .several([b], anchor: nil), "one row stays several: Select mode is on")
        #expect(none.tapping(b, picked: true).tapping(d, picked: true) == .several([b, d], anchor: nil))
        #expect(ListSelection.several([b, d], anchor: nil).tapping(b, picked: false) == .several([d], anchor: nil))
        #expect(ListSelection.several([d], anchor: nil).tapping(d, picked: false) == .several([], anchor: nil))
    }

    @Test func aTapInSelectModeSaysWhereTheRowEndsUpHoweverOftenItIsTold() {
        let picked = ListSelection.several([b], anchor: nil)
        #expect(picked.tapping(b, picked: true) == picked)
        #expect(picked.tapping(c, picked: false) == picked)
    }

    @Test func aTapInSelectModeStartsFromNothingWhenNothingWasSelected() {
        #expect(ListSelection.none.tapping(b, picked: true) == .several([b], anchor: nil))
        #expect(
            ListSelection.reading(a).tapping(b, picked: true) == .several([b], anchor: nil),
            "the conversation read beside the list isn't picked along")
        #expect(ListSelection.reading(a).tapping(a, picked: false) == .several([], anchor: nil))
    }

    @Test func selectModePicksTheRowsItIsGivenAndNoOthers() {
        #expect(ListSelection.selecting([]) == .several([], anchor: nil), "as it begins, with Select mode on")
        #expect(ListSelection.selecting([b, a]) == .several([a, b], anchor: nil))
    }

    @Test func selectModeEndsWithNothingPicked() {
        #expect(ListSelection.several([a, b], anchor: nil).doneSelecting == ListSelection.none)
        #expect(ListSelection.several([], anchor: nil).doneSelecting == ListSelection.none)
        #expect(ListSelection.reading(a).doneSelecting == .reading(a), "Select mode wasn't on")
        #expect(ListSelection.none.doneSelecting == ListSelection.none)
    }

    @Test func noRowIsMarkedAsOpenOnceTheReaderIsBackAtTheList() {
        #expect(ListSelection.reading(a).notReading == ListSelection.none)
        #expect(ListSelection.none.notReading == ListSelection.none)
        let several = ListSelection.several([a, b], anchor: nil)
        #expect(several.notReading == several, "Select mode keeps its pick")
    }

    @Test func pickingTakesSeveralOrReadsOne() {
        #expect(ListSelection.picking([b, a]) == .several([a, b], anchor: .at(b, to: a)))
        #expect(ListSelection.picking([b]) == .reading(b))
        #expect(ListSelection.picking([]) == ListSelection.none)
    }
}
