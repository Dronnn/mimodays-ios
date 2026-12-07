import Core
import XCTest

/// N27: a pattern set in Settings locks a moment from its card, opens it again, and sends it to the vault.
/// The shake that opens the vault has no XCUITest call; the vault's own screens have snapshots.
final class PatternLockUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// The top row of a 4 × 4 pad: four dots in one straight drag.
    @MainActor
    private func drawTopRow(_ app: XCUIApplication) {
        guard let pad = app.shown("pattern.pad") else { return XCTFail("No pattern pad") }
        let margin = 0.16
        let start = pad.coordinate(withNormalizedOffset: CGVector(dx: margin, dy: margin))
        let end = pad.coordinate(withNormalizedOffset: CGVector(dx: 1 - margin, dy: margin))
        start.press(forDuration: 0.2, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
    }

    @MainActor
    func testAPatternLocksAMomentAndMovesItToTheVault() {
        let app = XCUIApplication()
        app.launchArguments = LaunchConfiguration(isUITesting: true, skipsOnboarding: true, seed: .populated, permissions: .granted).arguments
        app.launch()
        app.tabBars.firstMatch.buttons.element(boundBy: 1).tap()

        // PL01-PL03: Set pattern, 4 × 4, drawn twice.
        let settings = app.buttons["settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        app.buttons["settings.privacy"].firstMatch.tap()
        let setPattern = app.buttons["privacySettings.setPattern"]
        XCTAssertTrue(setPattern.waitForExistence(timeout: 5))
        setPattern.tap()
        let grid = app.buttons["4 × 4"]
        XCTAssertTrue(grid.waitForExistence(timeout: 5))
        grid.tap()
        drawTopRow(app)
        // The page slides away; "Draw it again" slides in, then the pattern with Save.
        XCTAssertTrue(app.descendants(matching: .any)["patternSetup.step.again"].waitForExistence(timeout: 5))
        // A slow runner may still be sliding the page in: a drawing it misses is drawn again.
        let set = app.buttons["patternSetup.set"]
        for _ in 0..<3 where !set.exists {
            sleep(1)
            drawTopRow(app)
            _ = set.waitForExistence(timeout: 4)
        }
        XCTAssertTrue(set.exists)
        set.tap()
        XCTAssertTrue(app.buttons["privacySettings.pattern"].waitForExistence(timeout: 5))
        // The page's back, not the Memories header's settings button under the sheet.
        app.buttons.matching(NSPredicate(format: "label == 'Settings' AND identifier != 'settings'")).firstMatch.tap()
        let done = app.buttons["settings.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()

        // PL06: the card's ••• locks it; PL08: covered until the pattern is drawn.
        let tiles = app.descendants(matching: .any).matching(identifier: "mosaic.piece")
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20))
        tiles.firstMatch.tap()
        let more = app.buttons["viewer.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.tap()
        app.buttons["viewer.lock"].tap()
        XCTAssertNotNil(app.shown("viewer.locked"))
        drawTopRow(app)
        XCTAssertTrue(more.waitForExistence(timeout: 5))

        // PL06: Move to the vault: the card goes back, the moment leaves the Mosaic.
        more.tap()
        app.buttons["viewer.vault"].tap()
        XCTAssertTrue(app.buttons["settings"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["viewer.more"].exists)
    }
}
