import Core
import XCTest

/// P3c §W7: Today › Add a moment › Log a mood; Save waits for a face, the saved mood leads Today with its name.
final class MoodUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    private func openAddMoment(_ identifier: String) {
        app = XCUIApplication()
        app.launchArguments = LaunchConfiguration(isUITesting: true, skipsOnboarding: true, seed: .empty, permissions: .granted).arguments
        app.launch()
        let menu = app.buttons["today.addMoment"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        let item = app.buttons[identifier]
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.tap()
    }

    @MainActor
    func testALoggedMoodLeadsToday() throws {
        openAddMoment("addMoment.mood")
        let save = app.buttons["logMood.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        try app.performAccessibilityAudit(for: XCUIAccessibilityAuditType.all.subtracting(.contrast))
        let calm = app.buttons["logMood.calm"]
        calm.tap()
        XCTAssertTrue(calm.isSelected)
        XCTAssertTrue(save.isEnabled)
        let words = app.textFields["logMood.words"]
        words.tap()
        words.typeText("Long walk")
        save.tap()

        let hero = app.descendants(matching: .any)["today.hero"]
        XCTAssertTrue(hero.waitForExistence(timeout: 10))
        XCTAssertTrue(hero.label.contains("Calm"), hero.label)
        XCTAssertTrue(hero.label.contains("Long walk"), hero.label)
    }

    /// Write a moment's Save and Cancel keep their own names (a name on the whole sheet used to cover them).
    @MainActor
    func testWriteAMomentKeepsItsButtons() {
        openAddMoment("addMoment.write")
        XCTAssertTrue(app.buttons["textMoment.save"].waitForExistence(timeout: 5))
        app.buttons["textMoment.cancel"].tap()
        XCTAssertTrue(app.buttons["today.addMoment"].waitForExistence(timeout: 5))
    }

    /// Add a moment › Import from Photos opens Photos' own picker; cancelling it returns to Today.
    @MainActor
    func testImportOpensThePhotosPicker() {
        openAddMoment("addMoment.import")
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        cancel.tap()
        XCTAssertTrue(app.buttons["today.addMoment"].waitForExistence(timeout: 5))
    }
}
