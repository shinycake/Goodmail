import XCTest

extension XCUIElement {
    /// Swipes this row left until `button` shows on it, and returns whether it did. On a busy machine a synthesized
    /// swipe sometimes arrives too short or too slow to pass halfway, and the row rightly springs back; that's the
    /// input, not the behavior under test. The button must sit on this row: a swipe XCTest held up, as behind an
    /// alert, lands where the row was, on whichever row has moved there since.
    @MainActor
    func swipeOpen(showing button: XCUIElement) -> Bool {
        retry(
            { swipeLeft(velocity: .slow) },
            until: { button.exists && frame.contains(CGPoint(x: button.frame.midX, y: button.frame.midY)) })
    }
}
