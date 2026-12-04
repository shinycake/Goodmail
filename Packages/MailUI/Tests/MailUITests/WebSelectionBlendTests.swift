import Testing
import UIKit

@testable import MailUI

@MainActor
struct WebSelectionBlendTests {
    @Test func darkModeLightensSelectionAndLightModeMultiplies() {
        #expect(WebSelectionBlend.blendFilter(for: .dark) == "lightenBlendMode")
        #expect(WebSelectionBlend.blendFilter(for: .light) == "multiplyBlendMode")
        #expect(WebSelectionBlend.blendFilter(for: .unspecified) == "multiplyBlendMode")
    }

    @Test func findsOnlyPlainContainerViewsAfterTheTextInputContentView() {
        final class FakeContent: UIView, UITextInput {
            func text(in range: UITextRange) -> String? { nil }
            func replace(_ range: UITextRange, withText text: String) {}
            var selectedTextRange: UITextRange?
            var markedTextRange: UITextRange? { nil }
            var markedTextStyle: [NSAttributedString.Key: Any]?
            func setMarkedText(_ markedText: String?, selectedRange: NSRange) {}
            func unmarkText() {}
            var beginningOfDocument: UITextPosition { UITextPosition() }
            var endOfDocument: UITextPosition { UITextPosition() }
            func textRange(from fromPosition: UITextPosition, to toPosition: UITextPosition) -> UITextRange? { nil }
            func position(from position: UITextPosition, offset: Int) -> UITextPosition? { nil }
            func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int)
                -> UITextPosition?
            { nil }
            func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult { .orderedSame }
            func offset(from: UITextPosition, to toPosition: UITextPosition) -> Int { 0 }
            var inputDelegate: (any UITextInputDelegate)?
            var tokenizer: any UITextInputTokenizer { UITextInputStringTokenizer(textInput: self) }
            func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
                nil
            }
            func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection)
                -> UITextRange?
            { nil }
            func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection)
                -> NSWritingDirection
            { .natural }
            func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}
            func firstRect(for range: UITextRange) -> CGRect { .zero }
            func caretRect(for position: UITextPosition) -> CGRect { .zero }
            func selectionRects(for range: UITextRange) -> [UITextSelectionRect] { [] }
            func closestPosition(to point: CGPoint) -> UITextPosition? { nil }
            func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? { nil }
            func characterRange(at point: CGPoint) -> UITextRange? { nil }
            var hasText: Bool { false }
            func insertText(_ text: String) {}
            func deleteBackward() {}
        }
        final class Scroller: UIView {}

        let scrollView = UIScrollView()
        let before = UIView()
        let content = FakeContent()
        let selectionHost = UIView()
        let scroller = Scroller()
        scrollView.addSubview(before)
        scrollView.addSubview(content)
        scrollView.addSubview(selectionHost)
        scrollView.addSubview(scroller)

        #expect(WebSelectionBlend.selectionHosts(in: scrollView) == [selectionHost])
    }
}
