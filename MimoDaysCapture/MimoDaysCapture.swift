import AppFeature
import AppIntents
import ExtensionKit
import LockedCameraCapture
import SwiftUI

/// P6.1 N14.1: the MimoDays camera on a locked iPhone. It opens with the camera settings the app last handed over.
@main
struct MimoDaysCapture: @MainActor LockedCameraCaptureExtension {
    var body: some LockedCameraCaptureExtensionScene {
        LockedCameraCaptureUIScene { session in
            LockScreenCameraHost(session: session)
        }
    }
}

/// Reads the app's settings first, but never waits long: iOS ends a capture extension that doesn't show a working
/// camera soon after it opens. Past the wait it opens with the defaults.
private struct LockScreenCameraHost: View {
    let session: LockedCameraCaptureSession
    @State private var settings: Data??

    var body: some View {
        if let settings {
            LockScreenCamera(session: session, cameraSettings: settings)
        } else {
            Color.black
                .ignoresSafeArea()
                // Whichever comes first; the other is dropped with this view.
                .task {
                    let read = (try? await CaptureMomentIntent.appContext)?.cameraSettings
                    if settings == nil { settings = .some(read) }
                }
                .task {
                    try? await Task.sleep(for: .milliseconds(300))
                    if settings == nil { settings = .some(nil) }
                }
        }
    }
}
