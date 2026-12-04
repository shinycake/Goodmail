import Testing
import UIKit

@testable import MailUI

@MainActor
struct RowClicksTests {
    /// A click on an open swipe button is the button's: picking the row would close the buttons before it lets go.
    @Test func aClickOnASwipeButtonIsTheButtons() {
        let action = SwipeAction(title: "Archive", symbol: "archivebox", tint: .clear, color: .systemPurple) { _ in }
        let overlay = SwipeOverlayView(actions: [action], side: .right)
        #expect(RowClicks.isOnRowButtons(overlay.buttons[0]))
    }

    @Test func aClickOnAQuickActionIsTheActions() {
        let view = HoverActionsView(actions: [])
        #expect(RowClicks.isOnRowButtons(view))
    }

    @Test func aClickOnTheRowPicksIt() {
        let row = UICollectionViewCell()
        let label = UILabel()
        row.contentView.addSubview(label)
        #expect(!RowClicks.isOnRowButtons(label))
        #expect(!RowClicks.isOnRowButtons(nil))
    }

    @Test func selectModeLeavesClicksToTheCollectionView() {
        let list = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
        let row = UICollectionViewCell()
        #expect(RowClicks.receives(row.contentView, in: list))
        list.isEditing = true
        #expect(!RowClicks.receives(row.contentView, in: list))
    }
}
