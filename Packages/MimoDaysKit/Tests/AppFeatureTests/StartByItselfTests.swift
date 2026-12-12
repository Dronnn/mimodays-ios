@testable import AppFeature
@testable import Core
import Foundation
import Testing

/// N14.2: opened from a surprise or a control, the camera starts by itself, at once or after a countdown; Off by
/// default, and never from the app's own buttons.
@MainActor
struct StartByItselfTests {
    private func camera(_ start: CameraSettings.StartByItself, captured: @escaping () -> Void = {}) -> CameraModel {
        var settings = CameraSettings()
        settings.opensIn = .photo
        let model = CameraModel(
            engine: SimulatedCaptureEngine(), store: InMemoryCameraSettingsStore(settings), isSurprise: true,
            microphoneStatus: { .granted }, onCapture: { _ in captured() }
        )
        model.startsByItself = start
        return model
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    @Test func offByDefaultAndKeptOnDevice() throws {
        #expect(CameraSettings().startsByItself == .off)
        var settings = CameraSettings()
        settings.startsByItself = .three
        let decoded = try JSONDecoder().decode(CameraSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.startsByItself == .three)
        let older = try JSONDecoder().decode(CameraSettings.self, from: Data(#"{"opensIn":"photo"}"#.utf8))
        #expect(older.startsByItself == .off)
    }

    @Test func atOnceTakesThePhotoWhenReady() async {
        var shots = 0
        let model = camera(.atOnce) { shots += 1 }
        await model.start()
        #expect(await eventually { shots == 1 })
        #expect(model.countdown == nil)
    }

    @Test func theCountdownCanBePutAway() async {
        var shots = 0
        let model = camera(.three) { shots += 1 }
        // It counts while `start` still reads the lenses: put away as soon as it shows, or a busy machine is past the 3.
        let started = Task { await model.start() }
        while model.countdown == nil, !started.isCancelled, shots == 0 { await Task.yield() }
        #expect(model.countdownLength == 3)
        model.cancelStartByItself()
        #expect(model.countdown == nil)
        await started.value
        try? await Task.sleep(for: .seconds(3.3))
        #expect(shots == 0)
    }

    @Test func onceAnOpening() async {
        var shots = 0
        let model = camera(.atOnce) { shots += 1 }
        await model.start()
        #expect(await eventually { shots == 1 })
        await model.stop() // Review
        await model.start() // Retake
        try? await Task.sleep(for: .milliseconds(300))
        #expect(shots == 1)
    }

    @Test func onlyFromASurpriseOrAControl() {
        let router = AppRouter()
        router.open(.capture(promptID: nil))
        #expect(router.capture?.mayStartByItself == false, "Today's own button")
        router.capture = nil
        router.open(.capture(promptID: UUID()))
        #expect(router.capture?.mayStartByItself == true, "a surprise")
        router.capture = nil
        CameraShortcut.isOpening = true
        router.open(CameraShortcut.route)
        CameraShortcut.isOpening = false
        #expect(router.capture?.mayStartByItself == true, "the Lock Screen, Control Center, Siri")
    }
}
