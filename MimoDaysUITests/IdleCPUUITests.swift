import Core
import XCTest

/// P3b: every main screen left alone uses next to no CPU, so MimoDays never burns the battery while it sits open
/// (Andrew, 2026-12-02, after onboarding ran at 110% on a new install). The app reports its own CPU time.
final class IdleCPUUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    private func launch(_ seed: LaunchConfiguration.Seed?, onboarding: Bool = false, whatsNew: Bool = false) {
        app = XCUIApplication()
        app.launchArguments = LaunchConfiguration(
            isUITesting: true, skipsOnboarding: !onboarding, seed: seed, permissions: .granted, showsWhatsNew: whatsNew, measuresCPU: true
        ).arguments
        app.launch()
    }

    /// A screen that only shows things. Measured 0.4-1.8% locally (2026-12-02); the rest is room for a busy runner.
    private static let still = 10.0
    /// A screen that plays clips over and over (onboarding, the Mosaic). Measured 7-18.5% locally.
    private static let playing = 40.0
    /// Hosted runners measure 3-30 times the local numbers (onboarding 45%, the camera 41%, 2026-12-02), so there only a
    /// loop that never stops fails: one spinning thread is about 100% on any machine, the 110% onboarding bug was.
    private static let runaway = 80.0
    private static let onCI = ProcessInfo.processInfo.environment["MIMODAYS_CI"] == "1"

    /// The app's CPU use while nobody touches it, in percent of one core: `settle` seconds for what opening started,
    /// then `seconds` measured, and no more than `limit`.
    @MainActor
    private func idleCPU(_ screen: String, limit: Double = IdleCPUUITests.still, settle: TimeInterval = 3, seconds: TimeInterval = 5) {
        let probe = app.descendants(matching: .any)["cpu.probe"]
        XCTAssertTrue(probe.waitForExistence(timeout: 10), "no CPU probe")
        Thread.sleep(forTimeInterval: settle)
        let start = reading(probe)
        Thread.sleep(forTimeInterval: seconds)
        let end = reading(probe)
        let percent = Double(end.cpu - start.cpu) / Double(end.clock - start.clock) * 100
        print("IDLE-CPU \(screen): \(String(format: "%.1f", percent))%")
        let attachment = XCTAttachment(string: String(format: "%.1f%%", percent))
        attachment.name = "Idle CPU \(screen)"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertLessThanOrEqual(percent, Self.onCI ? Self.runaway : limit, "\(screen) sits still at \(Int(percent))% CPU")
    }

    @MainActor
    private func reading(_ probe: XCUIElement) -> (cpu: Int64, clock: Int64) {
        let parts = (probe.value as? String ?? "").split(separator: " ").compactMap { Int64($0) }
        XCTAssertEqual(parts.count, 2, "unreadable CPU probe")
        return (parts.first ?? 0, parts.last ?? 0)
    }

    /// Every page before the reminders: some play clips over and over.
    @MainActor
    func testOnboarding() {
        launch(.empty, onboarding: true)
        for page in 1...8 {
            let next = app.buttons["onboarding.continue"].firstMatch
            XCTAssertTrue(next.waitForExistence(timeout: 10))
            idleCPU("onboarding page \(page)", limit: Self.playing)
            (app.buttons.matching(identifier: "onboarding.continue").allElementsBoundByIndex.first { $0.isHittable } ?? next).tap()
        }
    }

    @MainActor
    func testTodayEmpty() {
        launch(.empty)
        XCTAssertTrue(app.buttons["capture"].waitForExistence(timeout: 10))
        idleCPU("today empty")
    }

    @MainActor
    func testTodayWithMoments() {
        launch(.populated)
        XCTAssertTrue(app.descendants(matching: .any)["today.hero"].waitForExistence(timeout: 10))
        idleCPU("today populated")
    }

    @MainActor
    func testWhatsNew() {
        launch(.populated, whatsNew: true)
        XCTAssertTrue(app.buttons["whatsNew.rate"].waitForExistence(timeout: 10))
        idleCPU("whats new")
    }

    @MainActor
    func testMemories() {
        launch(.populated)
        app.tabBars.firstMatch.buttons.element(boundBy: 1).tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "mosaic.piece").firstMatch.waitForExistence(timeout: 10))
        idleCPU("memories")
    }

    @MainActor
    func testViewer() {
        launch(.populated)
        app.tabBars.firstMatch.buttons.element(boundBy: 1).tap()
        let tile = app.descendants(matching: .any).matching(identifier: "mosaic.piece").firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        tile.tap()
        XCTAssertTrue(app.buttons["viewer.favorite"].waitForExistence(timeout: 10))
        idleCPU("viewer")
    }

    @MainActor
    func testMosaic() {
        // A video among the pieces: its tile loops, which is what this measures.
        launch(.withVideo)
        // N28: the Mosaic is Memories' timeline.
        let memories = app.tabBars.firstMatch.buttons.element(boundBy: 1)
        XCTAssertTrue(memories.waitForExistence(timeout: 10))
        memories.tap()
        let video = app.buttons.matching(NSPredicate(format: "identifier == 'mosaic.piece' AND label BEGINSWITH 'Video'")).firstMatch
        XCTAssertTrue(video.waitForExistence(timeout: 30))
        idleCPU("mosaic", limit: Self.playing)
    }

    @MainActor
    func testMap() {
        launch(.populated)
        app.tabBars.firstMatch.buttons.element(boundBy: 2).tap()
        XCTAssertTrue(app.buttons["map.recentPlace"].waitForExistence(timeout: 20))
        idleCPU("map", settle: 5)
    }

    @MainActor
    func testMovies() {
        launch(.movie)
        // The seed saves its eight moments after launch: measured once they are all in, not while it works.
        let movie = app.buttons["today.movie"]
        XCTAssertTrue(movie.waitForExistence(timeout: 10))
        wait(for: [expectation(for: NSPredicate(format: "label CONTAINS '8 moments'"), evaluatedWith: movie)], timeout: 30)
        app.tabBars.firstMatch.buttons.element(boundBy: 3).tap()
        XCTAssertTrue(app.buttons["movies.new"].waitForExistence(timeout: 10))
        idleCPU("movies")
    }

    @MainActor
    func testSettings() {
        launch(.populated)
        app.tabBars.firstMatch.buttons.element(boundBy: 1).tap()
        let settings = app.buttons["settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        XCTAssertTrue(app.buttons["settings.camera"].firstMatch.waitForExistence(timeout: 5))
        idleCPU("settings")
    }

    @MainActor
    func testCamera() {
        launch(.empty)
        app.buttons["capture"].tap()
        XCTAssertTrue(app.buttons["camera.shutter"].waitForExistence(timeout: 10))
        idleCPU("camera")
    }
}
