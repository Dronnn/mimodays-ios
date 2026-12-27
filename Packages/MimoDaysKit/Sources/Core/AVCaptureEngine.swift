import AVFoundation
import QuartzCore
import Synchronization
import os

/// The device cameras. `AVCaptureMultiCamSession` with rear + front when supported, otherwise one
/// `AVCaptureSession` camera at a time. Each camera has its own photo and movie output (separate streams).
/// All session work runs on one serial queue. Interruptions (calls, background, heat) end a recording with
/// what it has; a media services reset restarts the session.
public final class AVCaptureEngine: CaptureEngine, @unchecked Sendable {
    private let queue = DispatchQueue(label: "MimoDays.capture")
    private static let logger = Logger(subsystem: "MimoDays", category: "Camera")
    /// The session running now: the main one, or N23's one-camera session while filming slow motion.
    private var session: AVCaptureSession
    /// Both cameras where the phone can, else one at a time (touched on `queue` once `init` has run).
    private let mainSession: AVCaptureSession
    /// N23 (SM01): a plain session for one camera at 120 or 240 fps, which two cameras at once never reach.
    private let slowSession = AVCaptureSession()
    /// N23: the slow-motion rate filmed at now; nil: normal video.
    private var slowRate: Int?
    private var isMultiCam: Bool { session is AVCaptureMultiCamSession }
    /// P3.4: the video size setting. Touched on `queue` only, once `init` has run.
    private var videoSize: VideoSize
    /// No camera format wider than the video size allows.
    private var maxFormatWidth: Int32 { videoSize.maxFormatWidth }
    /// A size asked for during a recording: the cameras change once it ends.
    private var resizesAfterRecording = false
    private var usesSelfie = true
    /// The main session's previews, for good.
    private let previews: [CameraPosition: AVCaptureVideoPreviewLayer]
    /// N23: the slow session's own preview, for good. One: a plain session keeps a single preview layer, a second one
    /// put in its place (Andrew's device log, 2026-12-07: the back camera's slow preview was "unknown to this session",
    /// so Slow-mo always fell back to video).
    private let slowPreview: AVCaptureVideoPreviewLayer
    /// N23: the camera filming in Slow-mo (on `queue`).
    private var slowPosition = CameraPosition.back
    /// What the screen hosts: the running session's preview (`CameraPreviewContainer`).
    private let containers: [CameraPosition: CameraPreviewContainer]
    /// The running session's previews (on `queue`).
    private var activePreviews: [CameraPosition: AVCaptureVideoPreviewLayer] {
        session === mainSession ? previews : [slowPosition: slowPreview]
    }

    // Touched on `queue` only.
    private var setup: CameraSetup?
    private var cameras: [CameraPosition: Camera] = [:]
    private var microphone: AVCaptureDeviceInput?
    private var backLens = BackLens.wide
    /// Each camera's shown multiplier, worked out once (on `queue`).
    private var multipliers: [String: Double] = [:]
    /// The rear camera may be the phone's virtual camera, which changes lens by itself as it zooms (P1.1). Off for the
    /// tier that tries the lens's own camera instead.
    private var usesVirtualBack = true
    /// Cameras whose focus and exposure the person locked: a new scene doesn't undo them.
    private var focusLocked: Set<CameraPosition> = []
    private var subjectObservers: [CameraPosition: any NSObjectProtocol] = [:]
    /// Where a zoom ramp is heading, so the label reads the stop, not a point on the way.
    private var rampTargets: [ObjectIdentifier: Double] = [:]
    private var recording: RecordingDelegate?
    private var pressure: [CameraPosition: CapturePressurePolicy.Level] = [:]
    /// The angles last asked for: connections made later (a lens change, a flip) start at them, not at portrait.
    private let previewAngle = Mutex<CGFloat>(90)
    private let captureAngle = Mutex<CGFloat>(90)
    /// Each camera's `sensorTurn`, added to the angles of its preview and movies.
    private let sensorTurns = Mutex<[CameraPosition: CGFloat]>([:])
    /// The same by camera (`uniqueID`), so iOS is asked once and a flip or slow motion takes no longer than before.
    /// Touched on `queue` only.
    private var knownTurns: [String: CGFloat] = [:]
    /// The frame rate the current setup needed to fit the system pressure budget; pressure relief stays below it.
    private var frameRateCap = 30
    /// The rate the cameras were last asked to run at: the cap, or less for heat and Low Power Mode.
    private var runningRate = 30
    /// N23: normal video's rate, 30 or 60; two cameras get it only where the budget holds.
    private var normalRate: Int
    private var pressureObservations: [CameraPosition: NSKeyValueObservation] = [:]
    /// Between `start()` and `stop()`: the session should be running.
    private var isActive = false
    private var lastInterruption: CaptureInterruption?
    /// Set once in `init`.
    private var observers: [any NSObjectProtocol] = []

    private let eventSink = CaptureEventRelay()
    public var events: AsyncStream<CaptureEvent> { eventSink.stream() }

    private struct Camera {
        var input: AVCaptureDeviceInput
        var photo: AVCapturePhotoOutput
        var movie: AVCaptureMovieFileOutput
    }

    @MainActor
    public init(videoSize: VideoSize = .high, frameRate: Int = 30) {
        let session = AVCaptureMultiCamSession.isMultiCamSupported ? AVCaptureMultiCamSession() : AVCaptureSession()
        self.videoSize = videoSize
        normalRate = frameRate == 60 ? 60 : 30
        frameRateCap = normalRate
        self.session = session
        mainSession = session
        let previews = Self.makePreviews(session)
        self.previews = previews
        slowPreview = AVCaptureVideoPreviewLayer(sessionWithNoConnection: slowSession)
        slowPreview.videoGravity = .resizeAspectFill
        containers = previews.mapValues(CameraPreviewContainer.init)
        observeSystem()
    }

    @MainActor
    private static func makePreviews(_ session: AVCaptureSession) -> [CameraPosition: AVCaptureVideoPreviewLayer] {
        Dictionary(uniqueKeysWithValues: CameraPosition.allCases.map { position in
            let layer = AVCaptureVideoPreviewLayer(sessionWithNoConnection: session)
            layer.videoGravity = .resizeAspectFill
            return (position, layer)
        })
    }

    /// The screen shows the running session's previews; never a layer moved between sessions (on `queue`). A camera
    /// the slow session doesn't film keeps the main one's, which shows nothing while that session stands.
    private func showActivePreviews() {
        let shown = activePreviews, containers = containers, previews = previews
        DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                for (position, container) in containers {
                    if let layer = shown[position] ?? previews[position] { container.show(layer) }
                }
            }
        }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        subjectObservers.values.forEach(NotificationCenter.default.removeObserver)
    }

    private func observeSystem() {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: nil, queue: nil) { [weak self] note in
                let raw = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? NSNumber)?.intValue
                let reason = raw.flatMap(AVCaptureSession.InterruptionReason.init(rawValue:)).map(CaptureInterruption.init) ?? .other
                let sender = Self.sender(note)
                guard let engine = self else { return }
                engine.queue.async {
                    guard engine.isCurrent(sender) else { return }
                    Self.logger.info("Session interrupted, reason \(raw ?? -1, privacy: .public)")
                    engine.lastInterruption = reason
                    engine.eventSink.yield(.interrupted(reason))
                }
            },
            center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: nil, queue: nil) { [weak self] note in
                let sender = Self.sender(note)
                guard let engine = self else { return }
                engine.queue.async {
                    guard engine.isCurrent(sender) else { return }
                    Self.logger.info("Session interruption ended")
                    engine.eventSink.yield(.resumed)
                }
            },
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: nil, queue: nil) { [weak self] note in
                let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
                let reset = error?.code == .mediaServicesWereReset
                Self.logger.error("Session runtime error \(error?.code.rawValue ?? 0, privacy: .public)")
                let sender = Self.sender(note)
                guard let engine = self else { return }
                engine.queue.async {
                    guard engine.isCurrent(sender) else { return }
                    engine.runtimeError(mediaServicesWereReset: reset)
                }
            },
            center.addObserver(forName: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil, queue: nil) { [weak self] _ in
                guard let engine = self else { return }
                engine.queue.async { engine.applyPressure() }
            },
        ]
    }

    /// The session a notification is about.
    private static func sender(_ note: Notification) -> ObjectIdentifier? { (note.object as AnyObject?).map(ObjectIdentifier.init) }

    /// The session running now sent it, not the one put aside (on `queue`).
    private func isCurrent(_ sender: ObjectIdentifier?) -> Bool { sender == ObjectIdentifier(session) }

    /// When the session was last started again after an error.
    private var restartedAfterError: Date?
    private var retriesAfterError = false

    /// The session stopped on an error: it's started again at once; when it won't run, it's an interruption that
    /// the next `start()` (the app coming back) tries again.
    private func runtimeError(mediaServicesWereReset: Bool) {
        guard isActive else { return }
        // Running again: an error queued behind one the restart already got past.
        if session.isRunning, !session.isInterrupted {
            if lastInterruption != nil || mediaServicesWereReset { eventSink.yield(.resumed) }
            lastInterruption = nil
            return
        }
        // Not again within seconds: a start that fails posts another error, which mustn't start it over and over.
        // It's tried once the pause is over.
        if let restartedAfterError, case let wait = 5 - Date().timeIntervalSince(restartedAfterError), wait > 0 {
            lastInterruption = .other
            eventSink.yield(.interrupted(.other))
            guard !retriesAfterError else { return }
            retriesAfterError = true
            queue.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self else { return }
                retriesAfterError = false
                runtimeError(mediaServicesWereReset: mediaServicesWereReset)
            }
            return
        }
        restartedAfterError = Date()
        session.startRunning()
        if session.isRunning, !session.isInterrupted {
            if lastInterruption != nil || mediaServicesWereReset { eventSink.yield(.resumed) }
            lastInterruption = nil
        } else {
            lastInterruption = .other
            eventSink.yield(.interrupted(.other))
        }
    }

    // MARK: Session

    public func start() async throws -> CameraSetup {
        try await onQueue {
            self.isActive = true
            self.restartedAfterError = nil
            if let setup = self.setup {
                if !self.session.isRunning {
                    self.session.startRunning()
                    // Running again after an error that said "interrupted": the shutter may work again.
                    if self.session.isRunning, !self.session.isInterrupted, self.lastInterruption != nil {
                        self.lastInterruption = nil
                        self.eventSink.yield(.resumed)
                    }
                }
                return setup
            }
            let setup = try self.configureWithinBudget()
            self.setup = setup
            self.session.startRunning()
            if self.session.isRunning, !self.session.isInterrupted, self.lastInterruption != nil {
                self.lastInterruption = nil
                self.eventSink.yield(.setupChanged(setup))
                self.eventSink.yield(.resumed)
            }
            return setup
        }
    }

    public func stop() async {
        _ = try? await onQueue {
            self.isActive = false
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    public func backLenses() async -> [BackLens] {
        (try? await onQueue {
            let paired = self.setup == .dual
            let own = BackLens.allCases.filter { self.physicalBackDevice($0, paired: paired) != nil }
            guard let device = self.cameras[.back]?.input.device, device.isVirtualDevice else { return own }
            // A lens the virtual camera lacks runs on its own: an iPhone 16 Pro has no triple camera beside the front
            // one, only the 0.5x/1x pair, so 5x is its telephoto alone (Andrew, 2026-11-23).
            let lenses = Self.lenses(of: device)
            return BackLens.allCases.filter { lenses.contains($0) || own.contains($0) }
        }) ?? [.wide]
    }

    public func setBackLens(_ lens: BackLens) async throws {
        try await onQueue {
            // A virtual camera has the lens already: it zooms to it, no new session (P1.2). Also when it is the chosen
            // lens: a pinch may have taken the camera to another one.
            if let device = self.cameras[.back]?.input.device, device.isVirtualDevice, Self.lenses(of: device).contains(lens) {
                self.backLens = lens
                if let factor = Self.stop(of: lens, on: device) { self.zoom(device, to: factor, smoothly: true) }
                return
            }
            // The lens's own camera chosen again: back to its own view from wherever a pinch left it.
            guard lens != self.backLens else {
                if let device = self.cameras[.back]?.input.device { self.zoom(device, to: 1, smoothly: true) }
                return
            }
            self.backLens = lens
            // N23: slow motion films with the wide camera; the lens is set up when normal video is back.
            guard let setup = self.setup, self.recording == nil, self.slowRate == nil, setup.positions.contains(.back) else { return }
            // Another lens costs the hardware differently: the setup is worked out again.
            self.removeAllCameras()
            let changed: CameraSetup
            do {
                changed = try self.configureWithinBudget()
            } catch {
                self.backLens = .wide
                do {
                    changed = try self.configureWithinBudget()
                } catch {
                    // No camera left: no setup, so captures fail instead of waiting for outputs that are gone.
                    self.setup = nil
                    throw error
                }
            }
            self.setup = changed
            self.applyPressure()
            if changed != setup { self.eventSink.yield(.setupChanged(changed)) }
        }
    }

    /// The phone's virtual rear cameras, the most lenses first.
    private static let virtualBackTypes: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera]

    private static func lensType(_ lens: BackLens) -> AVCaptureDevice.DeviceType {
        switch lens {
        case .ultraWide: .builtInUltraWideCamera
        case .wide: .builtInWideAngleCamera
        case .telephoto: .builtInTelephotoCamera
        }
    }

    /// With two cameras, a rear device counts only in a multi-camera set with the front one (P1.1).
    private func pairs(_ device: AVCaptureDevice, paired: Bool) -> Bool {
        guard paired, isMultiCam else { return true }
        guard let front = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) else { return false }
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: [device.deviceType, .builtInWideAngleCamera], mediaType: .video, position: .unspecified)
        return discovery.supportedMultiCamDeviceSets.contains { $0.contains(device) && $0.contains(front) }
    }

    private func physicalBackDevice(_ lens: BackLens, paired: Bool) -> AVCaptureDevice? {
        AVCaptureDevice.default(Self.lensType(lens), for: .video, position: .back).flatMap { pairs($0, paired: paired) ? $0 : nil }
    }

    /// The rear camera: the virtual one when this tier allows it and it pairs, else the chosen lens's own.
    private func backDevice(_ lens: BackLens, paired: Bool) -> AVCaptureDevice? {
        if usesVirtualBack, let virtual = Self.virtualBackTypes.lazy
            .compactMap({ AVCaptureDevice.default($0, for: .video, position: .back) })
            .first(where: { self.pairs($0, paired: paired) }) {
            return virtual
        }
        return physicalBackDevice(lens, paired: paired)
    }

    /// A virtual camera's lenses in zoom order.
    private static func lenses(of device: AVCaptureDevice) -> [BackLens] {
        device.constituentDevices.compactMap { constituent in
            switch constituent.deviceType {
            case .builtInUltraWideCamera: .ultraWide
            case .builtInWideAngleCamera: .wide
            case .builtInTelephotoCamera: .telephoto
            default: nil
            }
        }
    }

    /// The device zoom factors of a camera's lenses: 1, then where a virtual camera switches to each next lens.
    private static func stops(of device: AVCaptureDevice) -> [Double] {
        guard device.isVirtualDevice else { return [1] }
        return [1] + device.virtualDeviceSwitchOverVideoZoomFactors.map { Double(truncating: $0) }
    }

    private static func stop(of lens: BackLens, on device: AVCaptureDevice) -> Double? {
        let stops = stops(of: device)
        return lenses(of: device).firstIndex(of: lens).flatMap { $0 < stops.count ? stops[$0] : nil }
    }

    public func flip() async throws -> CameraSetup {
        try await onQueue {
            guard let setup = self.setup else { throw CaptureError.notRunning }
            guard case let .single(position) = setup, self.recording == nil else { return setup }
            let flipped = CameraSetup.single(position.other)
            self.frameRateCap = self.normalRate
            self.session.beginConfiguration()
            defer { self.session.commitConfiguration() }
            self.removeCamera(position)
            // The new camera is the first one while it's added: it may take the plain microphone.
            self.setup = flipped
            do {
                try self.addCamera(position.other, formatWidth: self.maxFormatWidth, paired: false)
                // N23: the other camera films slow motion too, at the most it has up to the rate asked for.
                if let rate = self.slowRate { self.slowRate = try self.setSlowFormat(rate, position.other) }
            } catch {
                // The new camera may be half set up: out first, then the old one back as it was, slow motion included.
                self.removeCamera(position.other)
                self.setup = setup
                do {
                    try self.addCamera(position, formatWidth: self.maxFormatWidth, paired: false)
                    if let rate = self.slowRate { self.slowRate = try self.setSlowFormat(rate, position) }
                } catch {
                    // Not even the old one back: no setup, so the shutter says the camera isn't there instead of waiting.
                    self.removeCamera(position)
                    self.setup = nil
                }
                throw error
            }
            self.runningRate = self.frameRateCap
            return flipped
        }
    }

    // MARK: Slow motion (N23)

    public func slowMotionRates(for position: CameraPosition) async -> [Int] {
        let avPosition: AVCaptureDevice.Position = position == .back ? .back : .front
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: avPosition) else { return [] }
        let formats = device.formats.filter { Self.size($0).width <= 1920 }
        return [240, 120].filter { rate in formats.contains { Self.films($0, rate) } }
    }

    public func setSlowMotion(_ rate: Int?, on position: CameraPosition) async throws -> (setup: CameraSetup, rate: Int?) {
        try await onQueue {
            guard self.recording == nil else { throw CaptureError.alreadyRecording }
            let began = Date()
            defer {
                Self.logger.notice("Slow motion \(rate ?? 0, privacy: .public) set in \(Date().timeIntervalSince(began), privacy: .public) s")
            }
            // 120 ⇄ 240 on the camera already filming slowly: only its format changes. Taking everything off and
            // on again took 2-3 s (Andrew's device, 2026-12-08).
            if let rate, self.session === self.slowSession, self.slowPosition == position, self.cameras[position] != nil {
                self.session.beginConfiguration()
                let set = try? self.setSlowFormat(rate, position)
                self.session.commitConfiguration()
                if let set {
                    self.slowRate = set
                    return (.single(position), set)
                }
            }
            let hadMicrophone = self.microphone != nil
            let wasRunning = self.session.isRunning
            // Everything off the session in use: the other one takes the cameras and the microphone.
            self.removeMicrophone()
            self.removeAllCameras()
            let next = rate == nil ? self.mainSession : self.slowSession
            let turned = rate != nil && self.slowPosition != position
            if rate != nil { self.slowPosition = position }
            if next !== self.session {
                if wasRunning { self.session.stopRunning() }
                self.session = next
                self.showActivePreviews()
            } else if turned {
                // The one slow preview goes to the camera it films now.
                self.showActivePreviews()
            }
            self.slowRate = rate
            let setup: CameraSetup
            do {
                if let rate {
                    self.frameRateCap = rate
                    try self.configure(.single(position), formatWidth: nil)
                    self.session.beginConfiguration()
                    defer { self.session.commitConfiguration() }
                    self.slowRate = try self.setSlowFormat(rate, position)
                    setup = .single(position)
                } else {
                    setup = try self.configureWithinBudget()
                }
            } catch {
                Self.logger.error("Slow motion \(rate ?? 0, privacy: .public): \(error.localizedDescription, privacy: .public)")
                // Normal video again rather than no camera.
                self.removeAllCameras()
                self.slowRate = nil
                if self.session !== self.mainSession {
                    self.session.stopRunning()
                    self.session = self.mainSession
                    self.showActivePreviews()
                }
                self.setup = try? self.configureWithinBudget()
                if hadMicrophone { try? self.addMicrophone() }
                if self.isActive { self.session.startRunning() }
                throw error
            }
            self.setup = setup
            if hadMicrophone { try? self.addMicrophone() }
            if self.isActive, !self.session.isRunning { self.session.startRunning() }
            return (setup, self.slowRate)
        }
    }

    /// One format for 120 and 240, the widest up to 1080p that films the camera's fastest rate: another format frames
    /// the picture closer (Andrew's device, 2026-12-12). The rate asked for, else 120; returns the rate set. Inside a
    /// session configuration, on `queue`.
    private func setSlowFormat(_ rate: Int, _ position: CameraPosition) throws -> Int {
        guard let device = cameras[position]?.input.device else { throw CaptureError.configurationFailed }
        let formats = device.formats.filter { Self.size($0).width <= 1920 }
        func widest(_ rate: Int) -> AVCaptureDevice.Format? {
            formats.filter { Self.films($0, rate) }.max { Self.size($0).width < Self.size($1).width }
        }
        let fastest = [240, 120].lazy.compactMap(widest).first
        let chosen = [rate, 120].filter { $0 <= rate }.lazy.compactMap { set in
            (fastest.flatMap { Self.films($0, set) ? $0 : nil } ?? widest(set)).map { ($0, set) }
        }.first
        guard let (format, set) = chosen else { throw CaptureError.configurationFailed }
        try device.lockForConfiguration()
        if device.activeFormat != format { device.activeFormat = format }
        device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: CMTimeScale(set))
        device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: CMTimeScale(set))
        device.unlockForConfiguration()
        Self.logger.notice("Slow format \(Self.size(format).width, privacy: .public)x\(Self.size(format).height, privacy: .public) at \(set, privacy: .public) fps, field of view \(format.videoFieldOfView, privacy: .public), zoom \(device.videoZoomFactor, privacy: .public)")
        frameRateCap = set
        return set
    }

    /// The microphone off the session in use (on `queue`).
    private func removeMicrophone() {
        guard let microphone else { return }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        // Connections made by hand go by hand, before the input that feeds them.
        for connection in session.connections where connection.inputPorts.contains(where: { $0.input === microphone }) {
            session.removeConnection(connection)
        }
        session.removeInput(microphone)
        self.microphone = nil
    }

    /// Sound is on: a microphone that couldn't be added (a slow-motion switch, a call holding it) is tried again at the
    /// shutter rather than a silent clip saved (on `queue`).
    private var wantsMicrophone = false

    /// The microphone on the session in use, connected to every camera's movie (on `queue`).
    private func addMicrophone() throws {
        guard microphone == nil else { return }
        guard let device = AVCaptureDevice.default(for: .audio) else { throw CaptureError.configurationFailed }
        let input = try deviceInput(device)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddInput(input) else {
            Self.logger.error("Microphone: the session takes no input, slow \(self.session === self.slowSession, privacy: .public)")
            throw CaptureError.configurationFailed
        }
        session.addInputWithNoConnections(input)
        microphone = input
        do {
            for (position, camera) in cameras { try connectMicrophone(to: camera.movie, position) }
        } catch {
            // Kept, it would make the next "on" a no-op while nothing records sound.
            for connection in session.connections where connection.inputPorts.contains(where: { $0.input === input }) {
                session.removeConnection(connection)
            }
            session.removeInput(input)
            microphone = nil
            throw error
        }
    }

    public func setMicrophone(_ enabled: Bool) async throws {
        try await onQueue {
            self.wantsMicrophone = enabled
            // Never under a take: the microphone pulled out of a recording ends it, its file lost. Done when it ends.
            guard self.recording == nil else { return }
            if enabled { try self.addMicrophone() } else { self.removeMicrophone() }
        }
    }

    /// Rare lock failures leave the light as it was; the recording itself is unaffected.
    public func setTorch(_ flash: FlashMode) async {
        let mode = AVCaptureDevice.TorchMode(flash)
        try? await onQueue {
            guard let device = self.cameras[.back]?.input.device, device.hasTorch, device.isTorchModeSupported(mode) else { return }
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            device.torchMode = mode
        }
    }

    /// 90 is portrait; 0 has the top of the phone to the left, 180 to the right. Device check: C.7.
    private static func rotationAngle(_ hold: DeviceHold) -> CGFloat {
        switch hold {
        case .upright: 90
        case .landscapeLeft: 0
        case .landscapeRight: 180
        }
    }

    /// What a photo or movie connection of the camera at `position` is turned by for the hold's `angle`. The front
    /// camera's captures are mirrored before they're turned, so sideways they take the other half turn: with the back
    /// camera's angle its photos and videos came out upside down (Andrew's device, 2026-11-23). Upright both are 90.
    static func recordingAngle(_ angle: CGFloat, for position: CameraPosition) -> CGFloat {
        guard position == .front, angle == 0 || angle == 180 else { return angle }
        return 180 - angle
    }

    /// The selfie camera showed and recorded people sideways on an iPhone 18 Pro (screenshot, 2026-12-27; Kara wrote of
    /// the same). Newer front cameras sit a quarter turn off the older ones the angles above were set for, so the front
    /// camera's angles are turned by how far its portrait angle is from 90. iOS tells it from 27 on; on 26 the angle a
    /// new connection starts at does. Cameras that sit like the old ones get 0 and nothing changes. Previews and movies
    /// only: photos iOS turns itself (`isCameraSensorOrientationCompensationEnabled`), and on that iPhone they were
    /// upright without the turn.
    private func sensorTurn(of device: AVCaptureDevice, _ port: AVCaptureInput.Port) -> CGFloat {
        // Every back camera sits the way the angles were set for, and stays out of this.
        guard device.position == .front else { return 0 }
        if let known = knownTurns[device.uniqueID] { return known }
        let turn: CGFloat
        if #available(iOS 27, *) {
            let portrait = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
                .videoRotationAngleRelative(toDeviceOrientation: .portrait)
            turn = Self.sensorTurn(portraitAngle: portrait)
        } else if #available(iOS 26, *) {
            // The first iPhones with such a camera came with iOS 26. Not told this time: asked again the next.
            guard let start = startAngle(of: port) else { return 0 }
            turn = Self.sensorTurn(startAngle: start)
        } else {
            turn = 0
        }
        knownTurns[device.uniqueID] = turn
        return turn
    }

    /// The angle iOS gives a new video data connection of `port`: one added and taken out again in the same
    /// configuration, so nothing ever runs through it.
    private func startAngle(of port: AVCaptureInput.Port) -> CGFloat? {
        let output = AVCaptureVideoDataOutput()
        guard session.canAddOutput(output) else { return nil }
        session.addOutputWithNoConnections(output)
        defer { session.removeOutput(output) }
        let connection = AVCaptureConnection(inputPorts: [port], output: output)
        guard session.canAddConnection(connection) else { return nil }
        session.addConnection(connection)
        defer { session.removeConnection(connection) }
        return connection.videoRotationAngle
    }

    /// The turn for a front camera whose new connections start at `startAngle`: 270 on iPhone 17 and 17 Pro Max, upright
    /// at 0 (measured by others on iOS 26). Older iPhones start at 0 and some iPads at 180: both stay as they were.
    static func sensorTurn(startAngle: CGFloat) -> CGFloat {
        startAngle == 270 ? sensorTurn(portraitAngle: 0) : 0
    }

    /// The turn for a camera whose portrait angle is `portraitAngle`: 0 for 90, 270 for 0. Anything not a quarter turn
    /// is taken as 0.
    static func sensorTurn(portraitAngle: CGFloat) -> CGFloat {
        guard portraitAngle.truncatingRemainder(dividingBy: 90) == 0 else { return 0 }
        return turned(portraitAngle, by: -90)
    }

    /// `angle` turned by `turn`, kept in 0..<360.
    static func turned(_ angle: CGFloat, by turn: CGFloat) -> CGFloat {
        let sum = (angle + turn).truncatingRemainder(dividingBy: 360)
        return sum < 0 ? sum + 360 : sum
    }

    @MainActor
    public func setPreviewHold(_ hold: DeviceHold) {
        let angle = Self.rotationAngle(hold)
        // Under the lock, so a connection made on the session queue at the same time can't apply an older angle after this.
        previewAngle.withLock { stored in
            stored = angle
            let turns = sensorTurns.withLock { $0 }
            let shown = previews.map { ($0.key, $0.value) } + containers.map { ($0.key, $0.value.preview) }
            for (position, preview) in shown {
                let angle = Self.turned(angle, by: turns[position] ?? 0)
                if let connection = preview.connection, connection.isVideoRotationAngleSupported(angle) {
                    connection.videoRotationAngle = angle
                }
            }
        }
    }

    public func setCaptureHold(_ hold: DeviceHold) async {
        let angle = Self.rotationAngle(hold)
        captureAngle.withLock { $0 = angle }
        try? await onQueue {
            let turns = self.sensorTurns.withLock { $0 }
            for (position, camera) in self.cameras {
                let photo = Self.recordingAngle(angle, for: position)
                let movie = Self.turned(photo, by: turns[position] ?? 0)
                for (connection, angle) in [(camera.photo.connection(with: .video), photo), (camera.movie.connection(with: .video), movie)] {
                    if let connection, connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
                }
            }
        }
    }

    @MainActor
    public func previewLayer(for position: CameraPosition) -> CALayer? {
        containers[position]
    }

    // MARK: Photo

    public func capturePhoto(flash: FlashMode, silent: Bool, only: CameraPosition?) async throws -> CapturedPhoto {
        // Two cameras at once offer no photo flash: the rear light stands in, lit a moment before the shot.
        let offered = (try? await onQueue { self.cameras[.back]?.photo.supportedFlashModes }) ?? nil
        // Only when the rear camera takes part: a front-only shot lights nothing behind the phone.
        let lights = flash != .off && (only == nil || only == .back) && offered.map { !$0.contains(AVCaptureDevice.FlashMode(flash)) } == true
        Self.logger.info("Photo flash \(flash.rawValue, privacy: .public), offered \(offered?.map(\.rawValue) ?? [], privacy: .public), light \(lights)")
        if lights {
            await setTorch(flash)
            try? await Task.sleep(for: .milliseconds(300))
        }
        do {
            let photo = try await shoot(flash: lights ? .off : flash, silent: silent, only: only)
            if lights { await setTorch(.off) }
            return photo
        } catch {
            if lights { await setTorch(.off) }
            throw error
        }
    }

    private func shoot(flash: FlashMode, silent: Bool, only: CameraPosition?) async throws -> CapturedPhoto {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard let setup = self.setup, self.session.isRunning else {
                    continuation.resume(throwing: CaptureError.notRunning)
                    return
                }
                // Only cameras that are there: the batch waits for every position it's given.
                // A camera asked for alone and gone meanwhile fails the shot: the other one was hidden.
                let positions = setup.positions.filter { (only == nil || $0 == only) && self.cameras[$0] != nil }
                guard !positions.isEmpty else {
                    continuation.resume(throwing: CaptureError.notRunning)
                    return
                }
                let batch = PhotoBatch(positions: positions) { continuation.resume(with: $0) }
                for position in positions {
                    guard let output = self.cameras[position]?.photo else { continue }
                    let hevc = output.availablePhotoCodecTypes.contains(.hevc)
                    let settings = hevc ? AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc]) : AVCapturePhotoSettings()
                    settings.maxPhotoDimensions = output.maxPhotoDimensions
                    let mode = AVCaptureDevice.FlashMode(flash)
                    if position == .back, output.supportedFlashModes.contains(mode) { settings.flashMode = mode }
                    if silent, output.isShutterSoundSuppressionSupported { settings.isShutterSoundSuppressionEnabled = true }
                    output.capturePhoto(with: settings, delegate: batch.delegate(for: position, fileExtension: hevc ? "heic" : "jpg"))
                }
            }
        }
    }

    // MARK: Video

    public func record(limit: Duration?) async throws -> CapturedVideo {
        try await record(limit: limit, only: nil)
    }

    public func record(limit: Duration?, only: CameraPosition?) async throws -> CapturedVideo {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard let setup = self.setup, self.session.isRunning else {
                    continuation.resume(throwing: CaptureError.notRunning)
                    return
                }
                guard self.recording == nil else {
                    continuation.resume(throwing: CaptureError.alreadyRecording)
                    return
                }
                let wanted = setup.positions.filter { only == nil || $0 == only }
                let outputs = (wanted.isEmpty ? setup.positions : wanted)
                    .compactMap { position in self.cameras[position].map { (position, $0.movie) } }
                // Each stream stops cleanly before the disk is full, keeping what it has.
                guard let budget = CaptureStorage.freeBytes().flatMap({ CaptureStorage.budgetPerStream(freeBytes: $0, streams: outputs.count) })
                else {
                    continuation.resume(throwing: CaptureError.lowStorage)
                    return
                }
                self.lastInterruption = nil
                if self.wantsMicrophone, self.microphone == nil {
                    do { try self.addMicrophone() } catch { Self.logger.error("Microphone at the shutter: \(error.localizedDescription, privacy: .public)") }
                }
                // Sound off records none: any sound connection left on an output is switched off for this recording.
                func isSound(_ connection: AVCaptureConnection) -> Bool { connection.inputPorts.contains { $0.mediaType == .audio } }
                let hasAudio = self.microphone != nil && outputs.contains { $0.1.connections.contains(where: isSound) }
                // Sound on, yet no microphone: the take goes on silent rather than being lost, and review says so.
                let soundLost = self.wantsMicrophone && !hasAudio
                for (_, movie) in outputs {
                    for connection in movie.connections where isSound(connection) {
                        connection.isEnabled = hasAudio
                    }
                }
                Self.logger.info("Recording, sound \(hasAudio), sound connections \(outputs.map { $0.1.connections.filter { $0.isEnabled && $0.inputPorts.contains { $0.mediaType == .audio } }.count }, privacy: .public)")
                let delegate = RecordingDelegate(
                    outputs: outputs.map { ($0.0, ObjectIdentifier($0.1)) }, hasAudio: hasAudio,
                    started: { self.eventSink.yield(.recordingStarted) },
                    // One stream failing ends the others too.
                    streamFailed: { Task { await self.stopRecording() } }
                ) { result in
                    self.queue.async {
                        self.recording = nil
                        self.setSmoothAutoFocus(false)
                        // Sound switched during the take: now.
                        if self.wantsMicrophone, self.microphone == nil { try? self.addMicrophone() }
                        if !self.wantsMicrophone, self.microphone != nil { self.removeMicrophone() }
                        if self.resizesAfterRecording {
                            self.resizesAfterRecording = false
                            self.reconfigureForSize()
                        }
                        // Pressure that rose while recording can drop the selfie camera now.
                        self.applyPressure()
                        // The session tells why it was interrupted; the movie output only that it was.
                        continuation.resume(with: result.map { video in
                            var video = video
                            if video.interruption == .other, let reason = self.lastInterruption { video.interruption = reason }
                            if soundLost { video.soundLost = true }
                            return video
                        })
                    }
                }
                self.recording = delegate
                self.setSmoothAutoFocus(true)
                let maximum = limit.map { CMTime(seconds: TimeInterval($0.components.seconds), preferredTimescale: 600) } ?? .invalid
                for (position, movie) in outputs {
                    movie.maxRecordedDuration = maximum
                    movie.maxRecordedFileSize = budget
                    self.applyCompression(to: movie)
                    do {
                        movie.startRecording(to: try CaptureFiles.temporaryURL("mov"), recordingDelegate: delegate)
                    } catch {
                        delegate.fail(position)
                    }
                }
            }
        }
    }

    public func stopRecording() async {
        _ = try? await onQueue {
            // An output asked to start that hasn't yet isn't `isRecording`: it stops as soon as it starts.
            self.recording?.requestStop()
            for camera in self.cameras.values where camera.movie.isRecording {
                camera.movie.stopRecording()
            }
        }
    }

    public func setVideoSize(_ size: VideoSize) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                defer { continuation.resume() }
                let widthChanged = size.maxFormatWidth != self.videoSize.maxFormatWidth
                self.videoSize = size
                // The bit rate applies from the next take; another width needs the cameras set up again.
                // N23: slow motion keeps its own format; the size applies when normal video is back.
                guard widthChanged, self.setup != nil, self.slowRate == nil else { return }
                if self.recording != nil {
                    self.resizesAfterRecording = true
                } else {
                    self.reconfigureForSize()
                }
            }
        }
    }

    public func setFrameRate(_ rate: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                defer { continuation.resume() }
                let rate = rate == 60 ? 60 : 30
                guard rate != self.normalRate else { return }
                self.normalRate = rate
                // As a new size: slow motion keeps its own rate; a recording finishes at the one it began with.
                guard self.setup != nil, self.slowRate == nil else { return }
                if self.recording != nil {
                    self.resizesAfterRecording = true
                } else {
                    self.reconfigureForSize()
                }
            }
        }
    }

    public var pairsCameras: Bool { AVCaptureMultiCamSession.isMultiCamSupported }

    public func setUsesSelfie(_ uses: Bool) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                defer { continuation.resume() }
                guard uses != self.usesSelfie else { return }
                self.usesSelfie = uses
                guard self.isMultiCam, self.setup != nil, self.slowRate == nil else { return }
                if self.recording != nil {
                    self.resizesAfterRecording = true
                } else {
                    // Back with both: also from the selfie camera alone.
                    self.reconfigureForSize(keepsFront: !uses)
                }
            }
        }
    }

    public func reducedWidth() async -> Int32? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Int32?, Never>) in
            queue.async {
                guard self.setup == .dual, let device = self.cameras[.back]?.input.device else { return continuation.resume(returning: nil) }
                let width = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription).width
                continuation.resume(returning: width < self.maxFormatWidth ? width : nil)
            }
        }
    }

    public func reducedFrameRate() async -> Int? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Int?, Never>) in
            queue.async {
                let reduced = self.setup != nil && self.slowRate == nil && self.runningRate < self.normalRate
                continuation.resume(returning: reduced ? self.runningRate : nil)
            }
        }
    }

    /// The cameras again at the video size's width, keeping what the setup can (P3.3).
    private func reconfigureForSize(keepsFront: Bool = true) {
        guard let setup else { return }
        removeAllCameras()
        if !isMultiCam { session.sessionPreset = maxFormatWidth < 1920 ? .hd1280x720 : .high }
        do {
            // The selfie camera alone (flipped where one camera runs at a time) stays the selfie camera.
            let changed: CameraSetup
            if setup == .single(.front), keepsFront {
                frameRateCap = normalRate
                do {
                    try configure(setup, formatWidth: maxFormatWidth)
                    changed = setup
                } catch {
                    // The selfie camera can't come back at this size: what runs within the budget, rather than none.
                    removeAllCameras()
                    changed = try configureWithinBudget()
                }
            } else {
                changed = try configureWithinBudget()
            }
            self.setup = changed
            applyPressure()
            // Also the same setup: its cameras are new, at their first zoom and with no lock (rev-camera 2).
            eventSink.yield(.setupChanged(changed))
        } catch {
            // No camera left: no setup, so captures fail instead of waiting for outputs that are gone. The screen says so,
            // and the next start (back in the app, or the camera opened again) sets it up anew.
            Self.logger.error("Video size: no camera fits, \(error.localizedDescription, privacy: .public)")
            self.setup = nil
            lastInterruption = .other
            eventSink.yield(.interrupted(.other))
        }
    }

    /// P3.2: HEVC where the output offers it, and the video size's bit rate where the output takes one. Only keys the
    /// output lists are set: any other is an exception, not an error. Without them the size changes the width alone.
    private func applyCompression(to movie: AVCaptureMovieFileOutput) {
        guard let connection = movie.connection(with: .video) else { return }
        let keys = movie.supportedOutputSettingsKeys(for: connection)
        let codecs = movie.availableVideoCodecTypes
        guard keys.contains(AVVideoCodecKey), let codec = codecs.contains(.hevc) ? .hevc : codecs.first else { return }
        var settings: [String: Any] = [AVVideoCodecKey: codec]
        if let bitRate = videoSize.averageBitRate, keys.contains(AVVideoCompressionPropertiesKey) {
            settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: bitRate]
        }
        movie.setOutputSettings(settings, for: connection)
        Self.logger.info("Video size \(self.videoSize.rawValue, privacy: .public): \(codec.rawValue, privacy: .public), bit rate \(self.videoSize.averageBitRate ?? 0, privacy: .public), keys \(keys, privacy: .public)")
    }

    // MARK: Configuration (on `queue`)

    /// Both cameras at the largest formats the hardware budget allows, then a lower frame rate if the
    /// system pressure cost is too high; the rear camera alone when nothing fits.
    private func configureWithinBudget() throws -> CameraSetup {
        frameRateCap = normalRate
        defer { runningRate = frameRateCap }
        usesVirtualBack = true
        guard let multiCam = session as? AVCaptureMultiCamSession else {
            try configureSingleBack(formatWidth: nil)
            return .single(.back)
        }
        // N30: the selfie camera off doesn't run unseen: it would cost battery and hold the rear one to the pair's sizes.
        guard usesSelfie else {
            try configureSingleBack(formatWidth: maxFormatWidth)
            return .single(.back)
        }
        // The virtual rear camera with the front one; then the lens's own camera with it, at the same tiers; then one
        // camera (P1.1). A pair that can't be added at one size (busy, over budget) tries the next size down.
        // A lens the virtual camera lacks (the 5x telephoto beside the selfie) goes straight to its own camera, when it
        // has one that pairs; a saved lens that doesn't (a backup from another phone) keeps the virtual one.
        let hasVirtualPair = backDevice(backLens, paired: true).map {
            $0.isVirtualDevice && (Self.lenses(of: $0).contains(backLens) || physicalBackDevice(backLens, paired: true) == nil)
        } == true
        for tier in CapturePressurePolicy.dualTiers(hasVirtualPair: hasVirtualPair, maxWidth: maxFormatWidth, frameRate: normalRate) {
            usesVirtualBack = tier.virtualBack
            if negotiateDual(multiCam, tier) { return .dual }
        }
        try configureSingleBack(formatWidth: maxFormatWidth)
        return .single(.back)
    }

    /// The rear camera alone: the virtual one, else the lens's own camera when the virtual one can't run here.
    private func configureSingleBack(formatWidth: Int32?) throws {
        usesVirtualBack = true
        // A pair that didn't come up may have held the rate down.
        frameRateCap = normalRate
        do {
            try configure(.single(.back), formatWidth: formatWidth)
        } catch where backDevice(backLens, paired: false)?.isVirtualDevice == true {
            usesVirtualBack = false
            frameRateCap = normalRate
            try configure(.single(.back), formatWidth: formatWidth)
        }
    }

    /// Both cameras at the tier's width, at the highest of its frame rates within the budget; false leaves no camera
    /// added.
    private func negotiateDual(_ multiCam: AVCaptureMultiCamSession, _ tier: CapturePressurePolicy.DualTier) -> Bool {
        guard (try? configure(.dual, formatWidth: tier.width, rate: tier.frameRates[0])) != nil else { return false }
        for frameRate in tier.frameRates {
            // The session prices a camera at its format's top rate unless the input caps it; both costs count,
            // and both cameras must take the rate.
            session.beginConfiguration()
            for camera in cameras.values { camera.input.videoMinFrameDurationOverride = CMTime(value: 1, timescale: CMTimeScale(frameRate)) }
            session.commitConfiguration()
            let took = setFrameRate(frameRate)
            // Whether 60 fps really runs with two cameras, from a device's log (Andrew, 2026-12-08).
            Self.logger.notice(
                "Dual \(tier.width, privacy: .public) wide, virtual \(tier.virtualBack, privacy: .public), at \(frameRate, privacy: .public) fps: took \(took, privacy: .public), hardware \(multiCam.hardwareCost, privacy: .public), pressure \(multiCam.systemPressureCost, privacy: .public)"
            )
            if took, multiCam.hardwareCost <= 1, multiCam.systemPressureCost <= CapturePressurePolicy.pressureLimit(frameRate: frameRate) {
                frameRateCap = frameRate
                return true
            }
        }
        removeAllCameras()
        return false
    }

    /// `rate`: what the formats must film; nil: normal video's rate.
    private func configure(_ setup: CameraSetup, formatWidth: Int32?, rate: Int? = nil) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if !isMultiCam { session.sessionPreset = maxFormatWidth < 1920 ? .hd1280x720 : .high }
        do {
            // Both cameras record at one size: the views swap, and Halves shows them side by side (P1.0a).
            let shared = setup == .dual ? formatWidth.flatMap { sharedDimensions($0, rate: rate ?? normalRate) } : nil
            for position in setup.positions {
                try addCamera(position, formatWidth: formatWidth, paired: setup == .dual, dimensions: shared, rate: rate)
            }
        } catch {
            removeAllCameras()
            throw error
        }
    }

    private func removeAllCameras() {
        session.beginConfiguration()
        CameraPosition.allCases.forEach(removeCamera)
        session.commitConfiguration()
    }

    /// Whether every camera took the rate; one that can't keeps its own.
    @discardableResult
    private func setFrameRate(_ frameRate: Int) -> Bool {
        var all = true
        for camera in cameras.values {
            let device = camera.input.device
            let supported = device.activeFormat.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= Double(frameRate) && Double(frameRate) <= $0.maxFrameRate
            }
            guard supported, (try? device.lockForConfiguration()) != nil else {
                all = false
                continue
            }
            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: CMTimeScale(frameRate))
            device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: CMTimeScale(frameRate))
            device.unlockForConfiguration()
        }
        return all
    }

    /// Heat or load on a camera: lower the frame rate, and drop the selfie camera when it gets critical.
    private func pressureChanged(_ level: CapturePressurePolicy.Level, on position: CameraPosition) {
        pressure[position] = level
        applyPressure()
    }

    /// The worst camera pressure, with Low Power Mode, applied to the setup.
    private func applyPressure() {
        // N23: slow motion keeps its rate; one camera has nothing to drop.
        guard let setup, slowRate == nil else { return }
        let response = CapturePressurePolicy.response(
            to: pressure.values.max() ?? .nominal, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
            setup: setup, isRecording: recording != nil, frameRateCap: frameRateCap
        )
        // A camera that hasn't the rate keeps its own.
        let took = setFrameRate(response.frameRate)
        if took, response.frameRate != runningRate {
            Self.logger.notice("Runs at \(response.frameRate, privacy: .public) fps: cap \(self.frameRateCap, privacy: .public), pressure \(self.pressure.values.max()?.rawValue ?? 0, privacy: .public), low power \(ProcessInfo.processInfo.isLowPowerModeEnabled, privacy: .public)")
        }
        if took { runningRate = response.frameRate }
        guard response.dropsSelfie else { return }
        session.beginConfiguration()
        removeCamera(.front)
        // One camera has no shared budget to stay under: back to the full rate once the heat passes.
        cameras[.back]?.input.videoMinFrameDurationOverride = .invalid
        session.commitConfiguration()
        frameRateCap = cameras[.back].map { Self.films($0.input.device.activeFormat, normalRate) } == true ? normalRate : 30
        self.setup = .single(.back)
        // The rear camera was slowed for the front one's heat: its own pressure sets its rate now.
        applyPressure()
        eventSink.yield(.setupChanged(.single(.back)))
    }

    private func device(for position: CameraPosition, paired: Bool) -> AVCaptureDevice? {
        let avPosition: AVCaptureDevice.Position = position == .back ? .back : .front
        // N23: the wide camera has the fastest formats.
        let chosen = position == .back && slowRate == nil ? backDevice(backLens, paired: paired) : nil
        return chosen ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: avPosition)
    }

    private func addCamera(_ position: CameraPosition, formatWidth: Int32?, paired: Bool, dimensions: CMVideoDimensions? = nil, rate: Int? = nil) throws {
        guard let device = device(for: position, paired: paired) else { throw CaptureError.cameraUnavailable }
        if isMultiCam, let formatWidth { try selectMultiCamFormat(device, maxWidth: formatWidth, dimensions: dimensions) }
        if rate ?? normalRate > 30, slowRate == nil { selectNormalRate(device, formatWidth: formatWidth) }
        let input = try deviceInput(device)
        guard session.canAddInput(input) else { throw CaptureError.configurationFailed }
        session.addInputWithNoConnections(input)
        let photo = AVCapturePhotoOutput()
        let movie = AVCaptureMovieFileOutput()
        var added: [AVCaptureOutput] = []
        // All of it or none: a camera half added isn't in `cameras`, so nothing would ever take it out again.
        do {
            guard let port = input.ports(for: .video, sourceDeviceType: device.deviceType, sourceDevicePosition: device.position).first
            else { throw CaptureError.configurationFailed }
            let turn = sensorTurn(of: device, port)
            sensorTurns.withLock { $0[position] = turn }
            for output in [photo, movie] as [AVCaptureOutput] {
                guard session.canAddOutput(output) else { throw CaptureError.configurationFailed }
                session.addOutputWithNoConnections(output)
                added.append(output)
                try connect(AVCaptureConnection(inputPorts: [port], output: output), position)
            }
            if let preview = activePreviews[position] {
                try connect(AVCaptureConnection(inputPort: port, videoPreviewLayer: preview), position)
            }
            if microphone != nil { try connectMicrophone(to: movie, position) }
        } catch {
            for connection in session.connections where connection.inputPorts.contains(where: { $0.input === input })
                || added.contains(where: { $0 === connection.output }) {
                session.removeConnection(connection)
            }
            added.forEach(session.removeOutput)
            session.removeInput(input)
            throw error
        }
        if let largest = device.activeFormat.supportedMaxPhotoDimensions.last { photo.maxPhotoDimensions = largest }
        cameras[position] = Camera(input: input, photo: photo, movie: movie)
        prepareFocus(device, position)
        if position == .back, let factor = Self.stop(of: backLens, on: device) ?? Self.stop(of: .wide, on: device) {
            zoom(device, to: factor, smoothly: false)
        }
        pressureObservations[position] = device.observe(\.systemPressureState, options: [.initial, .new]) { [weak self] device, _ in
            guard let engine = self else { return }
            let level = CapturePressurePolicy.Level(device.systemPressureState.level)
            // A camera removed since (the selfie dropped for heat) no longer has a say.
            engine.queue.async {
                guard engine.cameras[position]?.input.device === device else { return }
                engine.pressureChanged(level, on: position)
            }
        }
    }

    /// Portrait, and mirrored for the front camera, the way people see themselves.
    private func connect(_ connection: AVCaptureConnection, _ position: CameraPosition) throws {
        guard session.canAddConnection(connection) else { throw CaptureError.configurationFailed }
        session.addConnection(connection)
        let turn = connection.output is AVCapturePhotoOutput ? 0 : sensorTurns.withLock { $0[position] ?? 0 }
        func rotate(_ angle: CGFloat) {
            let angle = Self.turned(angle, by: turn)
            if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
        }
        if connection.videoPreviewLayer == nil {
            captureAngle.withLock { rotate(Self.recordingAngle($0, for: position)) }
        } else {
            previewAngle.withLock { rotate($0) }
        }
        if position == .front, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        // N32 (Andrew, 2026-12-05): zoomed in, a hand's shake shook the whole video. The back camera's recording is
        // stabilized, and its preview too where the phone offers a light mode for it.
        // Not before iOS 18.2, where the selfie's offset comes from the recordings' start callbacks, which the
        // stabilizer's delay would skew.
        if #available(iOS 18.2, *), position == .back, connection.isVideoStabilizationSupported,
           let format = (connection.inputPorts.first?.input as? AVCaptureDeviceInput)?.device.activeFormat {
            if connection.output is AVCaptureMovieFileOutput {
                // As the Camera app films: cinematic where the format has it, else the standard one.
                connection.preferredVideoStabilizationMode = format.isVideoStabilizationModeSupported(.cinematic) ? .cinematic : .standard
            } else if connection.videoPreviewLayer != nil, format.isVideoStabilizationModeSupported(.previewOptimized) {
                connection.preferredVideoStabilizationMode = .previewOptimized
            }
        }
    }

    /// Each camera's stream records the microphone facing its way, so whichever stream ends up the main one after a
    /// swap has the sound (Andrew, 2026-11-15). The first camera may fall back to the plain microphone; the second
    /// goes without sound rather than fail the camera.
    private func connectMicrophone(to movie: AVCaptureMovieFileOutput, _ position: CameraPosition) throws {
        guard let microphone else { return }
        let isFirst = position == setup?.positions.first ?? .back
        let avPosition: AVCaptureDevice.Position = position == .back ? .back : .front
        func ports(_ position: AVCaptureDevice.Position) -> [AVCaptureInput.Port] {
            microphone.ports(for: .audio, sourceDeviceType: microphone.device.deviceType, sourceDevicePosition: position)
        }
        // Slow motion's plain session refuses the microphones that face one way ("references an input port from a
        // constituent device", Andrew's device, 2026-12-12): its clips had no sound. There it's the plain one.
        let facing = isMultiCam ? ports(avPosition) : []
        let plain = ports(.unspecified) + microphone.ports.filter { $0.mediaType == .audio }
        let connection = (facing + plain).lazy.map { AVCaptureConnection(inputPorts: [$0], output: movie) }.first { self.session.canAddConnection($0) }
        guard let connection else {
            Self.logger.error("Microphone: no connection to the \(position.rawValue, privacy: .public) camera, ports \(facing.count + plain.count, privacy: .public), slow \(self.session === self.slowSession, privacy: .public)")
            if isFirst { throw CaptureError.configurationFailed }
            return
        }
        session.addConnection(connection)
    }

    private func removeCamera(_ position: CameraPosition) {
        pressureObservations[position] = nil
        pressure[position] = nil
        focusLocked.remove(position)
        subjectObservers.removeValue(forKey: position).map(NotificationCenter.default.removeObserver)
        guard let camera = cameras.removeValue(forKey: position) else { return }
        session.removeInput(camera.input)
        session.removeOutput(camera.photo)
        session.removeOutput(camera.movie)
    }

    /// The largest multi-camera format up to `maxWidth` pixels wide, so two cameras fit the hardware budget; with
    /// `dimensions`, one of exactly that size when the camera has it.
    private func selectMultiCamFormat(_ device: AVCaptureDevice, maxWidth: Int32, dimensions: CMVideoDimensions? = nil) throws {
        let formats = device.formats.filter(\.isMultiCamSupported)
        if let dimensions, let format = formats.first(where: { Self.same(Self.size($0), dimensions) }) {
            try device.lockForConfiguration()
            device.activeFormat = format
            device.unlockForConfiguration()
            return
        }
        guard let format = Self.largest(formats, upTo: maxWidth) ?? formats.min(by: { Self.size($0).width < Self.size($1).width }) else {
            throw CaptureError.configurationFailed
        }
        try device.lockForConfiguration()
        device.activeFormat = format
        device.unlockForConfiguration()
    }

    /// N23: a format that films normal video at 60 fps, the size the camera has now (or, without a chosen format, the
    /// widest within the video size); none keeps the format at 30.
    private func selectNormalRate(_ device: AVCaptureDevice, formatWidth: Int32?) {
        func films(_ format: AVCaptureDevice.Format) -> Bool {
            (!isMultiCam || format.isMultiCamSupported) && Self.films(format, normalRate)
        }
        let current = Self.size(device.activeFormat)
        let candidates = device.formats.filter(films)
        // Of formats this size, the one that sees the most: 60 fps frames the picture as 30 does.
        let format = isMultiCam
            ? candidates.filter { Self.same(Self.size($0), current) }.max { $0.videoFieldOfView < $1.videoFieldOfView }
            : Self.largest(candidates, upTo: formatWidth ?? maxFormatWidth)
        guard let format, (try? device.lockForConfiguration()) != nil else {
            // Pressure relief never asks this camera for a rate it doesn't have.
            frameRateCap = min(frameRateCap, 30)
            return
        }
        if format != device.activeFormat { device.activeFormat = format }
        let duration = CMTime(value: 1, timescale: CMTimeScale(normalRate))
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
        device.unlockForConfiguration()
    }

    /// Whether `format` films at exactly `rate` frames a second: inside one of its ranges, not only below a top.
    private static func films(_ format: AVCaptureDevice.Format, _ rate: Int) -> Bool {
        format.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= Double(rate) && Double(rate) <= $0.maxFrameRate }
    }

    private static func size(_ format: AVCaptureDevice.Format) -> CMVideoDimensions {
        CMVideoFormatDescriptionGetDimensions(format.formatDescription)
    }

    private static func same(_ a: CMVideoDimensions, _ b: CMVideoDimensions) -> Bool { a.width == b.width && a.height == b.height }

    /// The widest format up to `maxWidth`; of equal widths the first listed, as before (P1.0a keeps today's choice).
    private static func largest(_ formats: [AVCaptureDevice.Format], upTo maxWidth: Int32) -> AVCaptureDevice.Format? {
        formats.filter { size($0).width <= maxWidth }.max { size($0).width < size($1).width }
    }

    /// The size both cameras of a pair record at: the rear camera's usual choice when the front one has it, else the
    /// biggest size both have up to `maxWidth`, among formats that film `rate`; nil leaves each to its own (P1.0a).
    private func sharedDimensions(_ maxWidth: Int32, rate: Int) -> CMVideoDimensions? {
        guard let back = device(for: .back, paired: true), let front = device(for: .front, paired: true) else { return nil }
        func usable(_ device: AVCaptureDevice) -> [AVCaptureDevice.Format] {
            device.formats.filter { $0.isMultiCamSupported && Self.films($0, rate) }
        }
        let backFormats = usable(back)
        let frontSizes = usable(front).map(Self.size)
        func frontHas(_ size: CMVideoDimensions) -> Bool { frontSizes.contains { Self.same($0, size) } }
        if let usual = Self.largest(backFormats, upTo: maxWidth).map(Self.size), frontHas(usual) { return usual }
        return backFormats.map(Self.size)
            .filter { $0.width <= maxWidth && frontHas($0) }
            .max { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }
    }

    // MARK: Focus and zoom (on `queue`)

    /// Continuous focus and exposure from the middle, and a new look when the scene changes (P1.5).
    private func prepareFocus(_ device: AVCaptureDevice, _ position: CameraPosition) {
        resetFocus(device)
        subjectObservers.removeValue(forKey: position).map(NotificationCenter.default.removeObserver)
        subjectObservers[position] = NotificationCenter.default.addObserver(
            forName: AVCaptureDevice.subjectAreaDidChangeNotification, object: device, queue: nil
        ) { [weak self] _ in
            guard let engine = self else { return }
            engine.queue.async {
                guard engine.cameras[position]?.input.device === device, !engine.focusLocked.contains(position) else { return }
                engine.resetFocus(device)
            }
        }
    }

    /// While recording, focus moves slowly instead of hunting in the clip (P1.5); photos keep the quick one.
    private func setSmoothAutoFocus(_ on: Bool) {
        for camera in cameras.values {
            let device = camera.input.device
            guard device.isSmoothAutoFocusSupported, (try? device.lockForConfiguration()) != nil else { continue }
            device.isSmoothAutoFocusEnabled = on
            device.unlockForConfiguration()
        }
    }

    private func resetFocus(_ device: AVCaptureDevice) {
        guard (try? device.lockForConfiguration()) != nil else { return }
        defer { device.unlockForConfiguration() }
        let middle = CGPoint(x: 0.5, y: 0.5)
        if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = middle }
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = middle }
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        device.isSubjectAreaChangeMonitoringEnabled = true
    }

    public func focus(at point: CGPoint, on position: CameraPosition, lock: Bool) async -> FocusResult {
        (try? await onQueue { () -> FocusResult in
            guard let device = self.cameras[position]?.input.device, (try? device.lockForConfiguration()) != nil else { return .none }
            defer { device.unlockForConfiguration() }
            // A lock focuses and exposes once, then holds; a tap keeps following from the new point until the scene changes.
            let focusMode: AVCaptureDevice.FocusMode = lock ? .autoFocus : .continuousAutoFocus
            let exposureMode: AVCaptureDevice.ExposureMode = lock ? .autoExpose : .continuousAutoExposure
            let focuses = device.isFocusPointOfInterestSupported && device.isFocusModeSupported(focusMode)
            let exposes = device.isExposurePointOfInterestSupported && device.isExposureModeSupported(exposureMode)
            if focuses {
                device.focusPointOfInterest = point
                device.focusMode = focusMode
            }
            if exposes {
                device.exposurePointOfInterest = point
                device.exposureMode = exposureMode
            }
            let locks = lock && (focuses || exposes)
            if locks { self.focusLocked.insert(position) } else { self.focusLocked.remove(position) }
            return FocusResult(focuses: focuses, exposes: exposes, locks: locks)
        }) ?? .none
    }

    public func zoom(on position: CameraPosition) async -> CameraZoom? {
        try? await onQueue { () -> CameraZoom? in
            guard let device = self.cameras[position]?.input.device else { return nil }
            let multiplier = self.shownMultiplier(device)
            let minFactor = Double(device.minAvailableVideoZoomFactor)
            let maxFactor = max(minFactor, min(Double(device.maxAvailableVideoZoomFactor), CameraZoom.maxShown(multiplier: multiplier) / max(multiplier, 0.01)))
            // Each stop keeps its lens when the ones out of reach go.
            let lenses: [BackLens?] = device.isVirtualDevice ? Self.lenses(of: device) : []
            let stops = Self.stops(of: device).enumerated()
                .map { ($1, $0 < lenses.count ? lenses[$0] : nil) }
                .filter { $0.0 >= minFactor && $0.0 <= maxFactor }
            return CameraZoom(
                stops: stops.map(\.0),
                lenses: device.isVirtualDevice ? stops.compactMap(\.1) : [],
                minFactor: minFactor, maxFactor: maxFactor, shownMultiplier: multiplier,
                factor: device.isRampingVideoZoom ? self.rampTargets[ObjectIdentifier(device)] ?? Double(device.videoZoomFactor) : Double(device.videoZoomFactor)
            )
        }
    }

    /// What people read at the device's 1: its own multiplier, or for a lens running alone (the telephoto beside the
    /// selfie, which says 1) its place against the wide camera: from a virtual camera's switch-overs, else from the two
    /// views, to the half. 5×, 3×, 0.5×.
    private func shownMultiplier(_ device: AVCaptureDevice) -> Double {
        if let known = multipliers[device.uniqueID] { return known }
        let multiplier = Self.shownMultiplier(device)
        multipliers[device.uniqueID] = multiplier
        return multiplier
    }

    private static func shownMultiplier(_ device: AVCaptureDevice) -> Double {
        let given = Double(device.displayVideoZoomFactorMultiplier)
        guard !device.isVirtualDevice, given == 1, device.deviceType != .builtInWideAngleCamera,
              let wide = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: device.position)
        else { return given }
        // Exact where a virtual camera has both lenses: where it switches to each, against where it switches to the wide.
        for type in virtualBackTypes {
            guard let virtual = AVCaptureDevice.default(type, for: .video, position: device.position) else { continue }
            let lenses = virtual.constituentDevices.map(\.deviceType)
            let stops = stops(of: virtual)
            guard let own = lenses.firstIndex(of: device.deviceType), let wideIndex = lenses.firstIndex(of: .builtInWideAngleCamera),
                  own < stops.count, wideIndex < stops.count, stops[wideIndex] > 0 else { continue }
            return stops[own] / stops[wideIndex]
        }
        func halfWidth(_ device: AVCaptureDevice) -> Double { tan(Double(device.activeFormat.videoFieldOfView) * .pi / 360) }
        let ratio = halfWidth(wide) / max(halfWidth(device), 0.0001)
        return ratio > 0 ? max((ratio * 2).rounded() / 2, 0.5) : given
    }

    public func setZoom(_ factor: Double, on position: CameraPosition, smoothly: Bool) async {
        _ = try? await onQueue {
            guard let device = self.cameras[position]?.input.device else { return }
            self.zoom(device, to: factor, smoothly: smoothly)
        }
    }

    private func zoom(_ device: AVCaptureDevice, to factor: Double, smoothly: Bool) {
        let minFactor = device.minAvailableVideoZoomFactor
        let multiplier = shownMultiplier(device)
        let maxFactor = max(minFactor, min(device.maxAvailableVideoZoomFactor, CGFloat(CameraZoom.maxShown(multiplier: multiplier) / max(multiplier, 0.01))))
        let clamped = min(max(CGFloat(factor), minFactor), maxFactor)
        guard (try? device.lockForConfiguration()) != nil else { return }
        defer { device.unlockForConfiguration() }
        rampTargets[ObjectIdentifier(device)] = Double(clamped)
        if smoothly {
            device.ramp(toVideoZoomFactor: clamped, withRate: 8)
        } else {
            device.cancelVideoZoomRamp()
            device.videoZoomFactor = clamped
        }
    }

    /// Only once allowed: an input made before would raise the system prompt itself, without our explainer.
    private func deviceInput(_ device: AVCaptureDevice) throws -> AVCaptureDeviceInput {
        let media: AVMediaType = device.hasMediaType(.audio) ? .audio : .video
        guard AVCaptureDevice.authorizationStatus(for: media) == .authorized else { throw CaptureError.cameraUnavailable }
        do {
            return try AVCaptureDeviceInput(device: device)
        } catch {
            throw CaptureError.cameraUnavailable
        }
    }


    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }
}

// MARK: Delegates

/// Collects one photo per camera; succeeds only when every camera delivered.
private final class PhotoBatch: Sendable {
    private struct State {
        var results: [CameraPosition: URL?] = [:]
        var delegates: [PhotoDelegate] = []
    }

    private let positions: [CameraPosition]
    private let state = Mutex(State())
    private let completion: @Sendable (Result<CapturedPhoto, any Error>) -> Void

    init(positions: [CameraPosition], completion: @escaping @Sendable (Result<CapturedPhoto, any Error>) -> Void) {
        self.positions = positions
        self.completion = completion
    }

    /// The photo output doesn't keep its delegate alive; the batch does until it finishes.
    func delegate(for position: CameraPosition, fileExtension: String) -> PhotoDelegate {
        let delegate = PhotoDelegate(fileExtension: fileExtension) { [self] url in finish(position, url) }
        state.withLock { $0.delegates.append(delegate) }
        return delegate
    }

    private func finish(_ position: CameraPosition, _ url: URL?) {
        let outcome = state.withLock { state -> Result<CapturedPhoto, any Error>? in
            state.results.updateValue(url, forKey: position)
            guard state.results.count == positions.count else { return nil }
            state.delegates.removeAll()
            let urls = state.results.compactMapValues { $0 }
            // One camera failing doesn't lose the other's photo: it is kept as a one-camera moment.
            let taken = positions.filter { urls[$0] != nil }
            guard let main = taken.first, let mainURL = urls[main] else { return .failure(CaptureError.photoFailed) }
            let selfie = taken.dropFirst().first.flatMap { urls[$0] }
            return .success(CapturedPhoto(mainURL: mainURL, mainPosition: main, selfieURL: selfie))
        }
        if let outcome { completion(outcome) }
    }
}

private final class PhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate, Sendable {
    private let fileExtension: String
    private let completion: @Sendable (URL?) -> Void

    init(fileExtension: String, completion: @escaping @Sendable (URL?) -> Void) {
        self.fileExtension = fileExtension
        self.completion = completion
    }

    func photoOutput(_: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: (any Error)?) {
        guard error == nil, let data = photo.fileDataRepresentation(), !data.isEmpty else {
            completion(nil)
            return
        }
        do {
            let url = try CaptureFiles.temporaryURL(fileExtension)
            try data.write(to: url, options: .atomic)
            completion(url)
        } catch {
            completion(nil)
        }
    }
}

/// Follows every movie output of one recording and reports once all have finished.
private final class RecordingDelegate: NSObject, AVCaptureFileOutputRecordingDelegate, Sendable {
    private struct Stream {
        var position: CameraPosition
        /// Host time of the start callback; also says the stream has begun.
        var started: TimeInterval?
        /// Its first frame on the session clock (iOS 18.2 and later).
        var firstFrame: TimeInterval?
        var result: (url: URL, duration: TimeInterval)?
        var finished = false
        var failed = false
        var interruption: CaptureInterruption?
    }

    private let streams: Mutex<[ObjectIdentifier: Stream]>
    private let stopRequested = Mutex(false)
    private let hasAudio: Bool
    /// Once, as the first stream begins writing.
    private let started: @Sendable () -> Void
    private let streamFailed: @Sendable () -> Void
    private let completion: @Sendable (Result<CapturedVideo, any Error>) -> Void

    init(
        outputs: [(CameraPosition, ObjectIdentifier)], hasAudio: Bool, started: @escaping @Sendable () -> Void,
        streamFailed: @escaping @Sendable () -> Void, completion: @escaping @Sendable (Result<CapturedVideo, any Error>) -> Void
    ) {
        streams = Mutex(Dictionary(uniqueKeysWithValues: outputs.map { ($0.1, Stream(position: $0.0)) }))
        self.hasAudio = hasAudio
        self.started = started
        self.streamFailed = streamFailed
        self.completion = completion
    }

    /// A stream that could not start at all.
    func fail(_ position: CameraPosition) {
        let outcome = streams.withLock { streams -> Result<CapturedVideo, any Error>? in
            guard let key = streams.first(where: { $0.value.position == position })?.key else { return nil }
            streams[key]?.finished = true
            streams[key]?.failed = true
            return outcomeIfDone(streams)
        }
        streamFailed()
        if let outcome { completion(outcome) }
    }

    /// Stop, also for outputs still starting.
    func requestStop() {
        stopRequested.withLock { $0 = true }
    }

    /// iOS 18.0-18.1: the callback's time stands in for the first frame's.
    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo _: URL, from _: [AVCaptureConnection]) {
        didStart(output, firstFrame: nil)
    }

    /// iOS 18.2 and later call only this one: the first frame's time on the session clock, which both cameras share,
    /// so a late callback under load doesn't shift the selfie.
    @available(iOS 18.2, *)
    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo _: URL, startPTS: CMTime, from _: [AVCaptureConnection]) {
        didStart(output, firstFrame: startPTS.isNumeric ? startPTS.seconds : nil)
    }

    private func didStart(_ output: AVCaptureFileOutput, firstFrame: TimeInterval?) {
        if stopRequested.withLock({ $0 }) { output.stopRecording() }
        let now = CACurrentMediaTime()
        let isFirst = streams.withLock { streams in
            let first = !streams.values.contains { $0.started != nil }
            streams[ObjectIdentifier(output)]?.started = now
            streams[ObjectIdentifier(output)]?.firstFrame = firstFrame
            return first
        }
        if isFirst { started() }
    }

    func fileOutput(
        _ output: AVCaptureFileOutput, didFinishRecordingTo url: URL, from _: [AVCaptureConnection], error: (any Error)?
    ) {
        // Reaching the time limit, a stop or an interruption still "finishes successfully" with a playable file.
        let succeeded = error == nil
            || ((error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false)
        let duration = output.recordedDuration.seconds
        let interruption = error.flatMap { CaptureInterruption(endingRecording: $0) }
        let outcome = streams.withLock { streams -> Result<CapturedVideo, any Error>? in
            let key = ObjectIdentifier(output)
            streams[key]?.finished = true
            if succeeded, duration > 0 {
                streams[key]?.result = (url, duration)
                streams[key]?.interruption = interruption
            } else {
                streams[key]?.failed = true
                try? FileManager.default.removeItem(at: url)
            }
            return outcomeIfDone(streams)
        }
        if !succeeded { streamFailed() }
        if let outcome { completion(outcome) }
    }

    /// Never hands back a missing or empty stream; one camera failing keeps the other's clip as a one-camera moment.
    private func outcomeIfDone(_ streams: [ObjectIdentifier: Stream]) -> Result<CapturedVideo, any Error>? {
        guard streams.values.allSatisfy(\.finished) else { return nil }
        let ordered = streams.values.filter { !$0.failed && $0.result != nil }.sorted { $0.position == .back && $1.position == .front }
        guard let main = ordered.first, let mainResult = main.result else {
            streams.values.compactMap(\.result?.url).forEach { try? FileManager.default.removeItem(at: $0) }
            return .failure(CaptureError.recordingFailed)
        }
        let selfie = ordered.count > 1 ? ordered[1] : nil
        var offset: TimeInterval = 0
        // First frames when both streams have one, else both callback times: never one clock against the other.
        if let mainStart = main.firstFrame, let selfieStart = selfie?.firstFrame {
            offset = selfieStart - mainStart
        } else if let mainStart = main.started, let selfieStart = selfie?.started {
            offset = selfieStart - mainStart
        }
        return .success(CapturedVideo(
            mainURL: mainResult.url, mainPosition: main.position, selfieURL: selfie?.result?.url,
            duration: mainResult.duration, selfieOffset: offset, hasAudio: hasAudio,
            interruption: main.interruption ?? selfie?.interruption
        ))
    }
}

extension CapturePressurePolicy.Level {
    init(_ level: AVCaptureDevice.SystemPressureState.Level) {
        switch level {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        case .shutdown: self = .shutdown
        default: self = .serious
        }
    }
}

extension CaptureInterruption {
    init(_ reason: AVCaptureSession.InterruptionReason) {
        switch reason {
        case .videoDeviceNotAvailableInBackground: self = .background
        case .audioDeviceInUseByAnotherClient, .videoDeviceInUseByAnotherClient, .videoDeviceNotAvailableWithMultipleForegroundApps:
            self = .anotherApp
        case .videoDeviceNotAvailableDueToSystemPressure: self = .tooWarm
        default: self = .other
        }
    }

    /// Why a movie output stopped early; nil for a stop or the time limit. A session interruption is `.other`
    /// here and gets its reason from the session.
    init?(endingRecording error: any Error) {
        switch (error as? AVError)?.code {
        case .maximumDurationReached?: return nil
        case .diskFull?, .maximumFileSizeReached?: self = .lowStorage
        default: self = .other
        }
    }
}

private extension AVCaptureDevice.FlashMode {
    init(_ mode: FlashMode) {
        switch mode {
        case .off: self = .off
        case .auto: self = .auto
        case .on: self = .on
        }
    }
}

private extension AVCaptureDevice.TorchMode {
    init(_ mode: FlashMode) {
        switch mode {
        case .off: self = .off
        case .auto: self = .auto
        case .on: self = .on
        }
    }
}
