import Testing
import UIKit

@testable import MailUI

/// A section header removed while it is pinned leaves on attributes `MailboxListLayout` makes afresh, so UIKit lets
/// it go from the list's top scroll edge effect, and after each update the layout has UIKit look again at what lies
/// under that edge (see `MailboxListLayout`). The edge effect itself can't be checked here: the package's
/// tests run without a host app, so there is no scene to put the list in a window, and outside a window UIKit neither
/// animates the removal nor draws the effect. These tests hold the layout to its part: the leaving header moves and
/// fades exactly as the list's own attributes say, on attributes that carry no pin, and an update goes through
/// another top edge effect style and back to the list's own.
@MainActor
struct MailboxListLayoutTests {
    private static let header = UICollectionView.elementKindSectionHeader

    /// A list of two sections of 20 rows each, 400 by 800 points.
    @MainActor
    private struct List {
        let collectionView: UICollectionView
        let dataSource: UICollectionViewDiffableDataSource<Int, Int>

        init() {
            var configuration = UICollectionLayoutListConfiguration(appearance: .plain)
            configuration.headerMode = .supplementary
            collectionView = UICollectionView(
                frame: CGRect(x: 0, y: 0, width: 400, height: 800),
                collectionViewLayout: MailboxListLayout(configuration))
            let row = UICollectionView.CellRegistration<UICollectionViewListCell, Int> { _, _, _ in }
            let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
                elementKind: MailboxListLayoutTests.header
            ) { _, _, _ in }
            dataSource = UICollectionViewDiffableDataSource<Int, Int>(collectionView: collectionView) {
                view, indexPath, item in view.dequeueConfiguredReusableCell(using: row, for: indexPath, item: item)
            }
            dataSource.supplementaryViewProvider = { view, _, indexPath in
                view.dequeueConfiguredReusableSupplementary(using: header, for: indexPath)
            }
            var snapshot = NSDiffableDataSourceSnapshot<Int, Int>()
            snapshot.appendSections([0, 1])
            snapshot.appendItems(Array(0..<20), toSection: 0)
            snapshot.appendItems(Array(20..<40), toSection: 1)
            dataSource.apply(snapshot, animatingDifferences: false)
            collectionView.layoutIfNeeded()
        }

        func scroll(to offset: CGFloat) {
            collectionView.contentOffset.y = offset
            collectionView.layoutIfNeeded()
        }
    }

    /// The first section's header, pinned with the list scrolled into that section.
    private func pinnedHeader() throws -> UICollectionViewLayoutAttributes {
        let list = List()
        list.scroll(to: 200)
        let collectionView = list.collectionView
        let attributes = try #require(
            collectionView.collectionViewLayout.layoutAttributesForSupplementaryView(
                ofKind: Self.header, at: IndexPath(item: 0, section: 0)))
        try #require(attributes.frame.minY == collectionView.contentOffset.y, "the first section's header is pinned")
        return attributes
    }

    @Test func aLeavingHeaderMovesAndFadesAsTheListSays() throws {
        // As the list's own final attributes for it are: a copy of its pinned ones, moved and faded.
        let leaving = try #require(try pinnedHeader().copy() as? UICollectionViewLayoutAttributes)
        leaving.frame.origin.y += 60
        leaving.alpha = 0
        leaving.transform3D = CATransform3DMakeScale(0.5, 0.5, 1)

        let unpinned = MailboxListLayout.unpinned(leaving, ofKind: Self.header)

        #expect(unpinned.representedElementCategory == .supplementaryView)
        #expect(unpinned.representedElementKind == Self.header)
        #expect(unpinned.indexPath == leaving.indexPath)
        #expect(unpinned.frame == leaving.frame)
        #expect(unpinned.alpha == 0)
        #expect(CATransform3DEqualToTransform(unpinned.transform3D, leaving.transform3D))
        #expect(unpinned.zIndex == leaving.zIndex, "it stays over the rows it leaves above")
        #expect(unpinned.isHidden == leaving.isHidden)
        // Made afresh rather than copied: a copy would bring the pin along.
        #expect(unpinned !== leaving)
        #expect(type(of: unpinned) == UICollectionViewLayoutAttributes.self)
    }

    @Test func aLeavingFooterKeepsItsOwnAttributes() {
        let footer = UICollectionViewLayoutAttributes(
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter, with: IndexPath(item: 0, section: 1))
        footer.frame = CGRect(x: 0, y: 900, width: 400, height: 30)
        footer.alpha = 0

        #expect(MailboxListLayout.unpinned(footer, ofKind: UICollectionView.elementKindSectionFooter) === footer)
    }

    /// A top edge effect style a list may start with, and the one the layout passes through on its way back to it.
    enum StartingStyle: CaseIterable, Sendable {
        case automatic, hard

        @MainActor var style: UIScrollEdgeEffect.Style {
            switch self {
            case .automatic: .automatic
            case .hard: .hard
            }
        }

        @MainActor var passedThrough: UIScrollEdgeEffect.Style {
            switch self {
            case .automatic: .hard
            case .hard: .soft
            }
        }
    }

    @Test(arguments: StartingStyle.allCases)
    func anUpdateHasTheTopEdgeEffectLookAgainAndKeepTheListsStyle(_ starting: StartingStyle) {
        let list = List()
        // Into the second section, past rows the update takes away above.
        list.scroll(to: 600)
        let edge = list.collectionView.topEdgeEffect
        edge.style = starting.style
        let styles = StyleLog()
        // Key-value observing calls back on the thread that sets the style: the main actor, in the update below.
        let observation = edge.observe(\.style, options: .new) { _, change in
            MainActor.assumeIsolated { styles.seen.append(change.newValue) }
        }
        defer { observation.invalidate() }

        var snapshot = list.dataSource.snapshot()
        snapshot.deleteItems(Array(0..<5))
        list.dataSource.apply(snapshot, animatingDifferences: false)

        // Only a change of style has UIKit look again at what lies under the edge.
        #expect(styles.seen == [starting.passedThrough, starting.style])
        #expect(edge.style == starting.style)
    }
}

/// The styles a list's top edge effect was given, in order.
@MainActor
private final class StyleLog {
    var seen: [UIScrollEdgeEffect.Style?] = []
}
