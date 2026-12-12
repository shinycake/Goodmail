import UIKit

/// The mailbox list's layout: a plain list with section headers that pin to the top as it scrolls.
///
/// The section headers are pinned headers, and UIKit counts a pinned header in the list's top scroll edge effect. A
/// header whose section is removed while it is pinned leaves with its pinned attributes, and UIKit keeps counting the
/// hidden header waiting for reuse where it was when it left (seen on iOS 27.2). The edge effect then
/// blurs every row down to that place, as after trashing the last threads of a section scrolled under its header.
/// A leaving header gets attributes of its own instead, which carry the same motion and fade but never a pin, so
/// UIKit lets the header go from the edge effect as it leaves.
///
/// UIKit also decides whether rows lie under an edge effect, and so whether it blurs them, only when the list scrolls
/// or the effect's style changes. An update that removes rows above the ones on screen scrolls the list by their
/// height, to keep the rows on screen in place, before it has moved those rows (seen on iOS 27.2). With more than
/// the top bars' height removed, nothing lies under them at that moment, so the top edge effect stops blurring and
/// the rows that end up behind the bars stay sharp until the next scroll. Once an update has placed its rows, the
/// layout has UIKit look again at what lies under the top edge.
final class MailboxListLayout: UICollectionViewCompositionalLayout {
    convenience init(_ list: UICollectionLayoutListConfiguration) {
        self.init { _, environment in NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment) }
    }

    override func finalLayoutAttributesForDisappearingSupplementaryElement(
        ofKind elementKind: String, at elementIndexPath: IndexPath
    ) -> UICollectionViewLayoutAttributes? {
        guard
            let leaving = super.finalLayoutAttributesForDisappearingSupplementaryElement(
                ofKind: elementKind, at: elementIndexPath)
        else { return nil }
        return Self.unpinned(leaving, ofKind: elementKind)
    }

    override func finalizeCollectionViewUpdates() {
        super.finalizeCollectionViewUpdates()
        guard let edge = collectionView?.topEdgeEffect else { return }
        // Setting the style the effect already has changes nothing, so it goes through another one and back. Both
        // writes land in the same frame, so the other one never shows.
        let style = edge.style
        edge.style = style == .hard ? .soft : .hard
        edge.style = style
    }

    /// A leaving section header's place, look and order on screen, without the pin. Any other kind of supplementary
    /// view keeps its own attributes: only section headers pin.
    static func unpinned(
        _ attributes: UICollectionViewLayoutAttributes, ofKind elementKind: String
    ) -> UICollectionViewLayoutAttributes {
        guard elementKind == UICollectionView.elementKindSectionHeader else { return attributes }
        let unpinned = UICollectionViewLayoutAttributes(
            forSupplementaryViewOfKind: elementKind, with: attributes.indexPath)
        // Center and size rather than frame, which a transform changes.
        unpinned.center = attributes.center
        unpinned.size = attributes.size
        unpinned.transform3D = attributes.transform3D
        unpinned.alpha = attributes.alpha
        unpinned.zIndex = attributes.zIndex
        unpinned.isHidden = attributes.isHidden
        return unpinned
    }
}
