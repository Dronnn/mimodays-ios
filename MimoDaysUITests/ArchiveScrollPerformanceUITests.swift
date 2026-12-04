import Core
import XCTest

/// P5.4, N28: Memories' Mosaic scrolled through a year of moments (about 1,100), hitches and frame rate measured.
/// Local runs only: a hosted runner's simulator times the runner, not the app.
final class ArchiveScrollPerformanceUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["MIMODAYS_CI"] == "1", "Scrolling is timed on a local simulator only")
        continueAfterFailure = false
    }

    /// Launches with the year seeded and waits for all of it: the line for the months jumps to the end until the
    /// year's first month is there, then back to the top.
    @MainActor
    private func launchWithAYear() {
        app = XCUIApplication()
        app.launchArguments = LaunchConfiguration(isUITesting: true, skipsOnboarding: true, seed: .year, permissions: .granted).arguments
        app.launch()
        app.tabBars.firstMatch.buttons.element(boundBy: 1).tap()
        let scrubber = app.descendants(matching: .any)["memories.scrubber"]
        XCTAssertTrue(scrubber.waitForExistence(timeout: 120))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.dateFormat = "MMMM yyyy"
        let first = Calendar.current.date(byAdding: .day, value: -364, to: Date())!
        let oldest = app.staticTexts[formatter.string(from: first)]
        let deadline = Date().addingTimeInterval(600)
        repeat {
            scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.995)).tap()
        } while !oldest.waitForExistence(timeout: 10) && Date() < deadline
        XCTAssertTrue(oldest.exists)
        scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.005)).tap()
        XCTAssertTrue(app.buttons.matching(identifier: "mosaic.piece").firstMatch.waitForExistence(timeout: 20))
    }

    @MainActor
    func testTheMosaicScrollsThroughAYear() {
        launchWithAYear()
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTOSSignpostMetric.scrollDecelerationMetric, XCTOSSignpostMetric.scrollDraggingMetric], options: options) {
            for _ in 0..<6 { app.swipeUp(velocity: .fast) }
            for _ in 0..<6 { app.swipeDown(velocity: .fast) }
        }
    }
}
