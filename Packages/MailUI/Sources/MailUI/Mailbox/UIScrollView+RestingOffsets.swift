import UIKit

extension UIScrollView {
    /// The vertical offsets the content can rest at: from its top under the bars above it to its end above the bars
    /// below. Content too short to scroll rests only at its top.
    var restingOffsets: ClosedRange<CGFloat> {
        let insets = adjustedContentInset
        let top = -insets.top
        return top...max(top, contentSize.height + insets.bottom - bounds.height)
    }
}
