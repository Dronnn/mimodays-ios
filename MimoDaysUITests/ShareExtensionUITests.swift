import Core
import XCTest

/// P3d: Photos › Share › MimoDays shows the share screen; Save, and the photo is a moment when MimoDays opens.
final class ShareExtensionUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testAPhotoSharedFromPhotosBecomesAMoment() throws {
        // CI builds with CODE_SIGNING_ALLOWED=NO: no App Group entitlement, so the extension has no inbox to save into.
        try XCTSkipIf(ProcessInfo.processInfo.environment["MIMODAYS_CI"] == "1", "CI builds unsigned: no App Group")
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        photos.launch()
        // First launch: Photos' welcome.
        for (title, wait) in [("Continue", 8.0), ("Not Now", 3.0)] where photos.buttons[title].waitForExistence(timeout: wait) {
            photos.buttons[title].tap()
        }
        let photo = photos.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        // Photos reopens where it was left (a photo, a share sheet): back to the library grid.
        if !photo.waitForExistence(timeout: 5) {
            for button in [photos.buttons["Close"], photos.navigationBars.buttons.firstMatch, photos.buttons["LibraryTab"]] where button.exists {
                button.tap()
            }
        }
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        photo.tap()
        let share = photos.buttons["Share"]
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        share.tap()
        // Share's row lists a few apps; the rest are under More.
        var target = photos.cells.matching(identifier: "shareCell").matching(NSPredicate(format: "label == 'MimoDays'")).firstMatch
        if !target.waitForExistence(timeout: 5) {
            photos.cells.matching(identifier: "shareCell").matching(NSPredicate(format: "label == 'More'")).firstMatch.tap()
            target = photos.descendants(matching: .any).matching(NSPredicate(format: "label == 'MimoDays'")).firstMatch
        }
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        target.tap()
        let save = photos.buttons["share.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 15))
        let enabled = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: save)
        wait(for: [enabled], timeout: 15)
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 10))

        let app = XCUIApplication()
        app.launchArguments = LaunchConfiguration(isUITesting: true, skipsOnboarding: true, seed: .empty, permissions: .granted).arguments
        app.launch()
        // Memories: the photo is a moment on its own day.
        app.tabBars.buttons.element(boundBy: 1).tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "memories.tile").firstMatch.waitForExistence(timeout: 15))
    }
}
