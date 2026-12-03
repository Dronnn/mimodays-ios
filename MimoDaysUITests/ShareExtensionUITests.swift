import Core
import XCTest

/// P3d: Photos › Share › MimoDays shows the share screen; Save, and the photo is a moment when MimoDays opens.
final class ShareExtensionUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testAPhotoSharedFromPhotosBecomesAMoment() throws {
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        photos.launch()
        // First launch: Photos' welcome.
        for title in ["Continue", "Not Now"] where photos.buttons[title].waitForExistence(timeout: 3) {
            photos.buttons[title].tap()
        }
        let photo = photos.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        photo.tap()
        let share = photos.buttons["Share"]
        if !share.waitForExistence(timeout: 5) { print("TREE1", photos.debugDescription) }
        XCTAssertTrue(share.exists)
        share.tap()
        // Share's row lists a few apps; the rest are under More.
        var target = photos.cells.matching(identifier: "shareCell").matching(NSPredicate(format: "label == 'MimoDays'")).firstMatch
        if !target.waitForExistence(timeout: 5) {
            photos.cells.matching(identifier: "shareCell").matching(NSPredicate(format: "label == 'More'")).firstMatch.tap()
            target = photos.descendants(matching: .any).matching(NSPredicate(format: "label == 'MimoDays'")).firstMatch
            if !target.waitForExistence(timeout: 5) { print("TREE2", photos.debugDescription) }
        }
        XCTAssertTrue(target.exists)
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
        app.tabBars.buttons.element(boundBy: 1).tap()
        XCTAssertTrue(app.descendants(matching: .any)["mosaic.piece"].firstMatch.waitForExistence(timeout: 15) ||
            app.descendants(matching: .any).matching(identifier: "memories.tile").firstMatch.waitForExistence(timeout: 5))
    }
}
