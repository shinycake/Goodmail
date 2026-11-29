import XCTest

/// The M1 performance spike: a 50k-thread synthetic mailbox, opened and flicked through. Opt-in, as it takes minutes:
/// `scripts/ui-suite --perf` runs it (`PerformanceRun`).
final class ScrollPerformanceTests: XCTestCase {
    private static let threads = 50_000

    override func setUpWithError() throws {
        try PerformanceRun.requireOptIn()
        continueAfterFailure = false
    }

    /// From the list being built to its first rows, on the large mailbox. The first launch seeds it and isn't measured.
    @MainActor
    func testFirstRowsWith50kThreads() throws {
        let app = PerformanceRun.app(threads: Self.threads)
        PerformanceRun.launchToRows(app)
        measure(metrics: [PerformanceRun.signpost("MailboxFirstRows")]) {
            PerformanceRun.launchToRows(app)
        }
    }

    /// Select All in Select mode on the large mailbox, from the tap to every conversation being picked. The list was
    /// windowed before each one, so every measured tap reads the whole mailbox from the store again.
    @MainActor
    func testSelectAllWith50kThreads() throws {
        let app = PerformanceRun.app(threads: Self.threads)
        PerformanceRun.launchToRows(app)
        app.navigationBars.buttons["Select"].tap()
        let selectAll = app.navigationBars.buttons["Select All"]
        let deselectAll = app.navigationBars.buttons["Deselect All"]
        XCTAssertTrue(selectAll.waitForExistence(timeout: 10))
        let options = XCTMeasureOptions()
        options.invocationOptions = [.manuallyStop]
        measure(metrics: [PerformanceRun.signpost("SelectAll")], options: options) {
            selectAll.tap()
            XCTAssertTrue(deselectAll.waitForExistence(timeout: 120), "every conversation is selected")
            stopMeasuring()
            deselectAll.tap()
            XCTAssertTrue(selectAll.waitForExistence(timeout: 120), "none is selected")
        }
    }

    @MainActor
    func testScrollDecelerationWith50kThreads() throws {
        let app = PerformanceRun.app(threads: Self.threads)
        PerformanceRun.launchToRows(app)
        let list = app.collectionViews["mailbox"]
        let options = XCTMeasureOptions()
        options.invocationOptions = [.manuallyStop]
        measure(metrics: [XCTOSSignpostMetric.scrollDecelerationMetric], options: options) {
            list.swipeUp(velocity: .fast)
            stopMeasuring()
            list.swipeDown(velocity: .fast)
        }
    }
}
