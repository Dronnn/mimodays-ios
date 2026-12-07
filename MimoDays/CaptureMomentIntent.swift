import AppIntents
import Foundation
#if !WIDGET_EXTENSION && !CAPTURE_EXTENSION
import AppFeature
#endif

/// P6.1 N14.1: what the app hands the Lock Screen camera, which can't read the app's own files.
nonisolated struct CaptureMomentContext: Codable, Sendable {
    /// The camera settings as the app last kept them (JSON), so the Lock Screen camera opens the same way.
    var cameraSettings: Data?
}

/// P6.1 N14.1: the MimoDays Camera control. On a locked iPhone it opens the Lock Screen camera (the MimoDaysCapture
/// extension) without unlocking; unlocked, the app's own camera. Built into the app, the widget extension (its
/// control runs it) and the capture extension.
struct CaptureMomentIntent: CameraCaptureIntent {
    typealias AppContext = CaptureMomentContext

    static let title: LocalizedStringResource = "Take a Moment"
    static let description = IntentDescription("Opens the MimoDays camera, on the Lock Screen too.")

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION && !CAPTURE_EXTENSION
        CameraShortcut.request()
        #endif
        return .result()
    }
}
