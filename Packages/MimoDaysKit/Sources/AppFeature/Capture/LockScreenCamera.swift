@preconcurrency import AVFoundation
import Core
import DesignSystem
import Foundation
import LockedCameraCapture
import os
import SwiftUI

/// P6.1 N14.1: the MimoDays camera on a locked iPhone, from the camera control on the Lock Screen, in Control Center
/// or on the Action button. It opens as the app's camera does, with the settings the app last handed over; what's
/// taken waits in the session's folder and becomes a moment the next time MimoDays opens. No Review: nothing of the
/// archive can be read until the iPhone is unlocked.
public struct LockScreenCamera: View {
    private let content: URL
    private let settings: CameraSettings
    @State private var camera: CameraModel?
    /// Counts what was kept, so each shows its note once.
    @State private var kept = 0
    @State private var showsKept = false

    /// `cameraSettings`: the app's camera settings as JSON (`LockScreenCameraContext.cameraSettings`).
    public init(session: LockedCameraCaptureSession, cameraSettings: Data?) {
        content = session.sessionContentURL
        settings = cameraSettings.flatMap { try? JSONDecoder().decode(CameraSettings.self, from: $0) } ?? CameraSettings()
    }

    public var body: some View {
        ZStack(alignment: .top) {
            if let camera {
                CameraView(model: camera, closes: false) {}
            } else {
                CameraPalette.background.ignoresSafeArea()
            }
            if showsKept {
                keptNote
                    .padding(.top, 64)
                    .transition(.opacity)
            }
        }
        .task { if camera == nil { camera = makeCamera() } }
        .task(id: kept) {
            guard kept > 0 else { return }
            withAnimation { showsKept = true }
            try? await Task.sleep(for: .seconds(3))
            withAnimation { showsKept = false }
        }
    }

    private var keptNote: some View {
        Text("Kept. It's in MimoDays once you unlock.", bundle: .module, comment: "P6.1: after a photo or video on the Lock Screen camera; it becomes a moment when MimoDays opens")
            .textStyle(TextStyle(.body, size: 15, weight: 700, relativeTo: .subheadline, maximumScale: 1.4))
            .foregroundStyle(CameraPalette.cream)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(CameraPalette.controlScrim, in: Capsule())
            .padding(.horizontal, 24)
            .onAppear { AccessibilityNotification.Announcement(String(localized: "Kept. It's in MimoDays once you unlock.", bundle: .module)).post() }
    }

    private func makeCamera() -> CameraModel {
        let content = content
        let camera = CameraModel(
            engine: AVCaptureEngine(videoSize: settings.videoSize, frameRate: settings.videoFrameRate), store: InMemoryCameraSettingsStore(settings), isSurprise: false,
            orientation: MotionOrientationSensor(),
            microphoneStatus: { PermissionStatus(AVCaptureDevice.authorizationStatus(for: .audio)) },
            onCapture: { capture in
                do {
                    try LockedCaptures.keep(capture, in: content)
                    kept += 1
                } catch {
                    capture.discardFiles()
                    LockedCaptures.logger.error("A Lock Screen capture couldn't be kept: \(String(describing: error), privacy: .public)")
                }
            }
        )
        camera.keepsLateCaptures = true
        return camera
    }
}

/// P6.1: what the Lock Screen camera opens with. The app hands it over each time it leaves, so changes made in it
/// reach the Lock Screen camera.
public enum LockScreenCameraContext {
    @MainActor
    public static func cameraSettings() -> Data? {
        try? JSONEncoder().encode(UserDefaultsCameraSettingsStore().load())
    }
}

/// P6.1: the Lock Screen camera's captures on disk. Each in a folder of its own, named by the moment's id, with its
/// files and `capture.json`, written last: a folder without it was never finished.
enum LockedCaptures {
    static let captureName = "capture.json"
    static let logger = Logger(subsystem: "MimoDays", category: "LockScreenCamera")

    /// The extension's side: moves the capture's files into a new folder in `content`, then writes the capture.
    static func keep(_ capture: CaptureResult, in content: URL) throws {
        let folder = content.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var kept = capture
        try kept.mapFiles { url in
            let destination = folder.appending(path: url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
        try JSONEncoder().encode(kept).write(to: folder.appending(path: captureName), options: .atomic)
    }

    /// The app's side: every finished capture in `content`, oldest first, with its files where they are now and the
    /// id its moment gets. Not complete when the folder or a capture couldn't be read, or files wait without
    /// `capture.json`: then nothing may be cleared. An empty folder was left before anything moved in.
    static func read(_ content: URL) -> (captures: [(id: UUID, capture: CaptureResult)], isComplete: Bool) {
        guard let folders = try? FileManager.default.contentsOfDirectory(at: content, includingPropertiesForKeys: nil) else { return ([], false) }
        var isComplete = true
        let captures = folders.compactMap { folder -> (UUID, CaptureResult)? in
            guard let id = UUID(uuidString: folder.lastPathComponent) else { return nil }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
                isComplete = false
                return nil
            }
            // Files moved in but no capture.json (the camera stopped or couldn't write it): kept, so the folder isn't
            // cleared with the only copies in it.
            guard names.contains(captureName) else {
                if !names.isEmpty { isComplete = false }
                return nil
            }
            guard let data = try? Data(contentsOf: folder.appending(path: captureName)), var capture = try? JSONDecoder().decode(CaptureResult.self, from: data),
                  (try? capture.mapFiles({ folder.appending(path: $0.lastPathComponent) })) != nil
            else {
                isComplete = false
                return nil
            }
            return (id, capture)
        }
        return (captures.sorted { $0.1.capturedAt.instant < $1.1.capturedAt.instant }, isComplete)
    }

    /// What a capture is saved as: no words yet, the selfie window where it was on the camera.
    static func draft(_ capture: CaptureResult, id: UUID) -> MomentDraft {
        let window = capture.selfieURL == nil ? nil : capture.window.map {
            MemoryCardGeometry.windowLayout(format: capture.format, screenWidth: 402).windowFrame($0)
        }
        return MomentDraft(capture: capture, caption: "", window: window, momentID: id, edits: capture.edits)
    }
}

/// P6.1: what was taken on the Lock Screen comes in as moments while MimoDays is open: what waits at launch, and
/// what iOS hands over later. Then the system clears its folder. A moment already saved from a folder isn't saved
/// twice (its id is the folder's).
@MainActor
enum LockedCaptureIntake {
    private static var watcher: Task<Void, Never>?

    /// Once, for as long as the app runs, whichever window asks first (iPad has several).
    static func start(saver: MomentSaver) {
        guard watcher == nil else { return }
        watcher = Task {
            for await update in LockedCameraCaptureManager.shared.sessionContentUpdates {
                switch update {
                case let .initial(urls): for url in urls { await bringIn(url, saver: saver) }
                case let .added(url): await bringIn(url, saver: saver)
                case .removed: break
                @unknown default: break
                }
            }
        }
    }

    private static func bringIn(_ content: URL, saver: MomentSaver) async {
        let found = LockedCaptures.read(content)
        var allSaved = found.isComplete
        for (id, capture) in found.captures {
            do {
                _ = try await saver.save(LockedCaptures.draft(capture, id: id))
            } catch {
                allSaved = false
                LockedCaptures.logger.error("A Lock Screen capture couldn't be saved: \(String(describing: error), privacy: .public)")
            }
        }
        // Kept for the next launch when one couldn't be read or saved (no space, say).
        if allSaved { try? await LockedCameraCaptureManager.shared.invalidateSessionContent(at: content) }
    }
}
