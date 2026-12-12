@preconcurrency import AVFoundation
import AVKit
import Core
import DesignSystem
import Persistence
import SwiftUI

/// The camera (C01 photo, C01s surprise, C02 video idle, C03 recording, C04 selfie window, C05 single camera).
/// Dark in both appearances; sizes follow the 402 pt design.
struct CameraView: View {
    @State var model: CameraModel
    let onClose: () -> Void
    /// P6.1: the Lock Screen camera has no Close; a swipe up leaves it.
    let closes: Bool
    /// U01: the latest moment, bottom left; nil before the first one.
    let lastCapture: LastCapture?
    @State private var showsSettings = false
    /// C04: the selfie window sheet is open.
    @State private var adjustsSelfie: Bool
    /// The top safe-area inset, measured before the preview extends under the status bar.
    @State private var topInset: CGFloat = 0
    /// The surprise chip's height: a selfie window in its corner starts below it.
    @State private var chipHeight: CGFloat?
    /// C06c, our explainer before the microphone prompt.
    @State private var asker = PermissionAsker()
    /// TX03 from the camera: a new word (nil id) or one placed, typed again.
    @State private var typing: Typing?

    struct Typing: Identifiable {
        var pieceID: UUID?
        var id: String { pieceID?.uuidString ?? "new" }
    }
    @Environment(\.permissions) private var permissions
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How the window is turned: upright while the capture flow keeps it so (iPhone); on iPad it turns with the device.
    @State private var windowHold: DeviceHold
    /// Snapshots set the window's turn; the app reads it from the scene.
    private let fixedWindowHold: DeviceHold?

    init(
        model: CameraModel, adjustsSelfie: Bool = false, windowHold: DeviceHold? = nil, lastCapture: LastCapture? = nil, closes: Bool = true,
        onClose: @escaping () -> Void
    ) {
        _model = State(initialValue: model)
        self.closes = closes
        self.lastCapture = lastCapture
        _adjustsSelfie = State(initialValue: adjustsSelfie)
        _windowHold = State(initialValue: windowHold ?? .upright)
        fixedWindowHold = windowHold
        self.onClose = onClose
    }

    /// The window has turned with the device (iPad): the camera draws its sideways layout as it is (Andrew, 2026-11-15).
    private var followsWindow: Bool { windowHold.isLandscape }

    /// The turn for an area of the camera: the camera's own with the window upright, none when the window has turned.
    private func turn(_ screen: CGSize) -> CameraTurn {
        followsWindow
            ? CameraTurn(hold: .landscapeLeft, screen: screen, turnsItself: false)
            : CameraTurn(hold: model.layoutHold, screen: screen)
    }

    var body: some View {
        let layout = followsWindow ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        layout {
            preview
                .clipShape(UnevenRoundedRectangle(
                    bottomLeadingRadius: followsWindow ? 0 : 28, bottomTrailingRadius: 28,
                    topTrailingRadius: followsWindow ? 28 : 0, style: .continuous
                ))
                .ignoresSafeArea(edges: followsWindow ? [.top, .bottom, .leading] : .top)
            bottomBar
                .frame(width: followsWindow ? CameraChrome.Bar.height : nil, height: followsWindow ? nil : CameraChrome.Bar.height)
        }
        .background(CameraPalette.background.ignoresSafeArea())
        .onGeometryChange(for: CGFloat.self, of: { $0.safeAreaInsets.top }) { topInset = CameraChrome.topInset($0) }
        // The window's turn changes its size.
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { _ in
            windowHold = fixedWindowHold ?? OrientationLock.windowHold
        }
        .onChange(of: windowHold, initial: true) { _, hold in model.engine.setPreviewHold(hold) }
        .environment(\.colorScheme, .dark)
        // U07: one spring as the phone turns; Reduce Motion cross-fades instead.
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.35), value: model.layoutHold)
        // Sideways the status bar would run down the buttons' column; the Camera app hides it too.
        .statusBarHidden(model.layoutHold.isLandscape || followsWindow)
        .task { await model.start() }
        .onDisappear { model.close() }
        // P6.1: the volume and Camera Control buttons are the shutter too; the Lock Screen camera needs them.
        .onCameraCaptureEvent { event in
            if event.phase == .ended { Task { await model.shutter() } }
        }
        // P8.20: a minute's recording outlasts the auto-lock, which would stop it.
        .keepsScreenOn(model.isRecording)
        .sheet(isPresented: $showsSettings, onDismiss: explainMicrophone) {
            CameraSettingsSheet(settings: $model.settings, lenses: model.lenses, chooseLens: model.chooseBackLens, reducedWidth: model.reducedWidth, reducedFrameRate: model.reducedFrameRate, hasSelfie: model.hasSelfieCamera)
                // Heat or Low Power Mode may have changed it since.
                .task { await model.refreshReduced() }
        }
        .sheet(isPresented: $adjustsSelfie, onDismiss: explainMicrophone) {
            SelfieWindowSheet(placement: $model.settings.selfieWindow)
        }
        .sheet(item: $typing) { typing in
            let placed = model.pieces.all.first { $0.id == typing.pieceID }
            WordSheet(initial: placed.map { WordSheet.Word(text: $0.text, font: $0.font, color: $0.color, backing: $0.backing) } ?? .init()) { word in
                if let id = typing.pieceID {
                    model.pieces.setWord(id, word, at: model.pieceSeconds)
                } else if !word.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    model.pieces.add(.text, word: word, at: model.pieceSeconds)
                }
            }
        }
        // First time in Video with sound on and the microphone not asked yet (Andrew, 2026-11-13). Sound turned on in
        // the camera's sheet waits for it to close: the explainer can't be shown over it.
        .onChange(of: model.mode.records && model.settings.recordsSound, initial: true) { explainMicrophone() }
        .permissionExplainers(asker)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera")
    }

    /// Our explainer, then the system prompt, once Video wants sound and iOS hasn't asked yet.
    private func explainMicrophone() {
        guard model.mode.records, model.settings.recordsSound, !showsSettings, !adjustsSelfie else { return }
        Task {
            guard await permissions.status(of: .microphone) == .notDetermined else { return }
            _ = await asker.request(.microphone, screen: .microphone, using: permissions)
            // Asked as the camera's cover was still coming in, the explainer can be dropped: once more, after it.
            if asker.wasDropped, await permissions.status(of: .microphone) == .notDetermined,
               model.mode.records, model.settings.recordsSound, !showsSettings, !adjustsSelfie {
                _ = await asker.request(.microphone, screen: .microphone, using: permissions)
            }
            await model.refreshMicrophone()
        }
    }

    /// With Reduce Motion the controls are replaced (and cross-fade) when the phone turns, instead of moving.
    private var turnIdentity: DeviceHold {
        reduceMotion ? model.layoutHold : .upright
    }

    /// Mid-recording the layout keeps the recording's hold; only the chips turn to stay readable (U07).
    private func spin(_ turn: CameraTurn) -> Angle {
        turn.turnsItself ? CameraTurn(hold: model.hold, screen: turn.screen).angle - turn.angle : .zero
    }

    // MARK: Preview

    private var preview: some View {
        GeometryReader { proxy in
            let turn = turn(proxy.size)
            let chrome = CameraChrome(turn: turn, topInset: topInset, isRightToLeft: layoutDirection == .rightToLeft)
            let whole = CGRect(origin: .zero, size: turn.size)
            // The format's own way up fills the preview where the preview has about its shape (the iPhone: 9:16
            // upright, as before formats; 16:9 sideways); otherwise its shape is a frame inside it (U02, U03, U06),
            // as on the iPad's squarer screen.
            let ownWay = model.format == (turn.hold.isLandscape ? .landscape : .portrait)
            let fills = ownWay && abs(turn.size.width / max(turn.size.height, 1) / model.format.aspectRatio - 1) < 0.05
            let shape = fills ? whole : FormatMask.frame(model.format, in: turn.size)
            // While the phone is held the wrong way the window stays where the hold's own format has it (U03).
            let windowArea = fills || model.needsRotation ? whole : shape
            ZStack {
                CameraPalette.previewPlaceholder
                if let selfie = model.selfiePosition, model.showsHalves, !model.needsRotation {
                    halves(turn, shape: shape, selfie: selfie)
                } else {
                    InteractivePreview(model: model, position: model.mainPosition, activeArea: fills ? nil : turn.rect(shape))
                }
                if !fills {
                    FormatMask(frame: turn.rect(shape))
                }
                if placesPieces(turn), !model.pieces.all.isEmpty {
                    let frame = turn.rect(shape)
                    CameraPiecesLayer(model: model, size: frame.size) { typing = Typing(pieceID: $0) }
                        .position(x: frame.midX, y: frame.midY)
                }
                overPreview(turn, chrome, shape: shape, windowArea: windowArea, insideShape: !fills && windowArea == shape)
                    .id(turnIdentity)
                    .transition(.opacity)
                if let seconds = model.countdown {
                    StartByItselfCountdown(seconds: seconds, total: model.countdownLength, isVideo: model.mode.records, notNow: model.cancelStartByItself)
                        .transition(.opacity)
                }
            }
            // Boxes are placed on the screen left to right; each lays itself out in the language's direction.
            .environment(\.layoutDirection, .leftToRight)
        }
    }

    /// H.8: each camera fills its half of the format's frame, the big one first (top, or left held sideways);
    /// ↻ swaps them. The previews stay upright as the camera sees them, like the full one.
    private func halves(_ turn: CameraTurn, shape: CGRect, selfie: CameraPosition) -> some View {
        let (first, second) = HalvesArt.halves(shape.size)
        return ZStack(alignment: .topLeading) {
            ForEach([(model.mainPosition, first), (selfie, second)], id: \.0) { position, half in
                let rect = turn.rect(half.offsetBy(dx: shape.minX, dy: shape.minY))
                InteractivePreview(model: model, position: position)
                    .frame(width: rect.width, height: rect.height)
                    .clipped()
                    .position(x: rect.midX, y: rect.midY)
            }
        }
    }

    private func overPreview(_ turn: CameraTurn, _ chrome: CameraChrome, shape: CGRect, windowArea: CGRect, insideShape: Bool) -> some View {
        let direction = layoutDirection
        return ZStack {
            // U03/U06: while the phone is held the wrong way the hint has the preview to itself.
            if let selfie = model.selfiePosition, !model.needsRotation, !model.showsHalves {
                let chipBottom = model.isSurprise || model.repeating != nil ? chipHeight.map { chrome.surpriseChip.minY + $0 } : nil
                AdjustableSelfieWindow(
                    placement: $model.settings.selfieWindow, showsSheet: $adjustsSelfie,
                    layout: chrome.selfieWindow(in: windowArea, insideShape: insideShape, chipBottom: chipBottom),
                    isEnabled: !model.isRecording, turn: turn.angle, id: "camera.selfieWindow"
                ) {
                    CameraPreview(engine: model.engine, position: selfie)
                        .modifier(LiveLookModifier(look: model.look))
                }
                .turned(windowArea, turn, direction: .leftToRight)
            }
            if model.needsRotation {
                RotateHint(format: model.format)
                    .turned(CGRect(x: shape.midX - 150, y: shape.midY - 150, width: 300, height: 300), turn, direction: direction)
                    .transition(.opacity)
            }
            if model.recordingHasBegun {
                RecordingPill(model: model)
                    .rotationEffect(spin(turn))
                    .turned(chrome.timer, turn, direction: direction)
                // TX04: words, stickers and effects while filming too.
                if placesPieces(turn) {
                    effectsButton.turned(chrome.button(.more), turn, direction: direction)
                    tray(chrome, turn, direction)
                }
                FormatLockedChip(format: model.format)
                    .rotationEffect(spin(turn))
                    .turned(chrome.lockChip, turn, direction: direction)
                if !(model.pieces.isOpen && placesPieces(turn)) {
                    zoomLabel(turn, chrome.zoomLabel(above: chrome.lockChip), direction, spins: true)
                }
            } else {
                buttons(turn, chrome, direction)
                if model.isSurprise {
                    SurpriseChip()
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { chipHeight = $0 }
                        .turned(chrome.surpriseChip, turn, alignment: chrome.leading(.top), direction: direction)
                } else if let repeating = model.repeating {
                    SurpriseChip(title: Text("Then & Now · \(ThenNow.dateText(repeating))", bundle: .module), id: "camera.thenNow")
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { chipHeight = $0 }
                        .turned(chrome.surpriseChip, turn, alignment: chrome.leading(.top), direction: direction)
                }
                pickersAndNotes(turn, chrome, direction)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.needsRotation)
    }

    /// The 10/30/60 s picker under the format picker: Video, no note.
    private var showsDuration: Bool { model.notice == nil && !model.showsSingleCameraNote && model.mode.records }

    /// TX04 is drawn upright: pieces are placed while the phone is held the format's way up.
    private func placesPieces(_ turn: CameraTurn) -> Bool { !turn.hold.isLandscape && !model.needsRotation }

    private var effectsButton: some View {
        RoundButton(
            icon: .glyphSparkle, label: Text("Effects", bundle: .module), id: "camera.effects", isOn: model.pieces.isOpen, highlights: true
        ) {
            withAnimation(.easeInOut(duration: 0.2)) { model.pieces.isOpen.toggle() }
        }
    }

    /// TX04's tray, standing on the format picker.
    @ViewBuilder
    private func tray(_ chrome: CameraChrome, _ turn: CameraTurn, _ direction: LayoutDirection) -> some View {
        if model.pieces.isOpen {
            let picker = chrome.formatPicker(withDuration: !model.recordingHasBegun && showsDuration)
            CameraPiecesTray(model: model) { typing = Typing(pieceID: nil) }
                .turned(
                    CGRect(x: 12, y: picker.minY - 14 - CameraPiecesTray.height, width: turn.size.width - 24, height: CameraPiecesTray.height),
                    turn, direction: direction
                )
                .transition(.opacity)
        }
    }

    @ViewBuilder
    private func buttons(_ turn: CameraTurn, _ chrome: CameraChrome, _ direction: LayoutDirection) -> some View {
        if closes {
            RoundButton(icon: .glyphClose, label: Text("Close", bundle: .module), id: "capture.close", action: onClose)
                .turned(chrome.button(.close), turn, direction: direction)
        }
        if placesPieces(turn) {
            effectsButton.turned(chrome.button(.effects), turn, direction: direction)
        }
        RoundButton(
            icon: model.settings.flash.icon, label: Text("Flash", bundle: .module), id: "camera.flash",
            value: model.settings.flash.label
        ) { model.nextFlash() }
            .turned(chrome.button(.flash), turn, direction: direction)
        Group {
            if model.mode.records {
                RoundButton(
                    icon: model.microphoneOn ? .glyphSpeaker : .glyphMute,
                    label: Text("Sound", bundle: .module), id: "camera.sound", isOn: model.microphoneOn
                ) { model.toggleSound() }
                    .disabled(model.isRecording)
            } else {
                RoundButton(
                    icon: .glyphPiP, label: Text("Selfie window", bundle: .module), id: "camera.selfie",
                    isOn: model.selfiePosition != nil
                ) { model.toggleSelfie() }
                    .disabled(!model.canToggleSelfie || !model.settings.usesSelfie)
                    .opacity(model.canToggleSelfie && model.settings.usesSelfie ? 1 : 0.4)
            }
        }
        .turned(chrome.button(.middle), turn, direction: direction)
        RoundButton(icon: .glyphMore, label: Text("Camera settings", bundle: .module), id: "camera.more") {
            showsSettings = true
        }
        .turned(chrome.button(.more), turn, direction: direction)
        if model.mode == .slowMo, let rate = model.slowRate {
            // SM01: the rate, under •••; it switches 120 ⇄ 240 where the camera has both.
            let more = chrome.button(.more)
            SlowRateChip(rate: rate, switches: model.cameraSlowRates.count > 1) { model.nextSlowRate() }
                .disabled(model.isRecording)
                .turned(CGRect(x: more.maxX - 96, y: more.maxY + 12, width: 96, height: 36), turn, direction: direction)
        }
    }

    /// The notes stand on the format picker; the 10/30/60 s picker shows in Video when there's no note.
    @ViewBuilder
    private func pickersAndNotes(_ turn: CameraTurn, _ chrome: CameraChrome, _ direction: LayoutDirection) -> some View {
        let sideways = turn.hold.isLandscape
        let withDuration = showsDuration
        let picker = chrome.formatPicker(withDuration: withDuration)
        let zoom = chrome.zoomLabel(above: picker)
        // The notes stand on the zoom label when it shows.
        let base = showsZoomLabel ? zoom : picker
        if model.pieces.isOpen, placesPieces(turn) {
            // TX04: the tray takes the notes' and the zoom label's place.
            tray(chrome, turn, direction)
        } else if let notice = model.notice {
            CameraNote(notice)
                .turned(chrome.note(above: base, gap: model.mode.records ? 17 : 20), turn, alignment: .bottom, direction: direction)
        } else if model.mode == .slowMo, !model.isRecording {
            CameraNote(icon: .glyphInfo, text: Text("Slow-mo films with one camera", bundle: .module, comment: "Camera (SM01): note in Slow-mo mode"), id: "camera.slowMoNote")
                .turned(chrome.note(above: base, gap: 17), turn, alignment: .bottom, direction: direction)
        } else if model.showsSingleCameraNote {
            CameraNote(icon: .glyphInfo, text: Text("This iPhone can use one camera at a time. Tap ↻ to switch between you and the world.", bundle: .module), id: "camera.singleNote")
                .turned(chrome.note(above: base, gap: 20), turn, alignment: .bottom, direction: direction)
        }
        if !(model.pieces.isOpen && placesPieces(turn)) {
            zoomLabel(turn, zoom, direction, spins: false)
        }
        FormatPicker(selection: model.format) { format in
            withAnimation(.easeInOut(duration: 0.3)) { model.setFormat(format) }
        }
        .turned(picker, turn, alignment: Alignment(horizontal: sideways && withDuration ? chrome.physical(right: true) : .center, vertical: .center), direction: direction)
        if withDuration {
            DurationPicker(selection: $model.settings.videoLength, lengths: model.settings.lengths)
                .turned(chrome.durationPicker, turn, alignment: Alignment(horizontal: sideways ? chrome.physical(right: false) : .center, vertical: .center), direction: direction)
        }
    }

    private var showsZoomLabel: Bool { model.mainZoom != nil && !model.needsRotation }

    @ViewBuilder
    private func zoomLabel(_ turn: CameraTurn, _ box: CGRect, _ direction: LayoutDirection, spins: Bool) -> some View {
        if showsZoomLabel, let zoom = model.mainZoom {
            ZoomLabel(zoom: zoom) { model.nextZoomStop() }
                .rotationEffect(spins ? spin(turn) : .zero)
                .turned(box, turn, direction: direction)
        }
    }

    // MARK: Bottom

    private var bottomBar: some View {
        GeometryReader { proxy in
            let turn = turn(proxy.size)
            let bar = CameraChrome.Bar(turn: turn, isRightToLeft: layoutDirection == .rightToLeft)
            let sideways = turn.hold.isLandscape
            let direction = layoutDirection
            ZStack {
                // A held shutter (plan-5 P1.1) stays the same view while it records, so letting go still reaches it.
                if !model.isRecording || model.isHoldRecording {
                    ShutterButton(model: model) { Task { await model.shutter() } }
                        .disabled(!model.canCapture && !model.isHoldRecording)
                        .opacity(model.needsRotation && !model.isHoldRecording ? 0.35 : 1)
                        .accessibilityHint(model.needsRotation ? rotateHint : Text(verbatim: ""))
                        .turned(bar.shutter(84), turn, direction: direction)
                }
                if model.isHoldRecording {
                    // Only the held shutter while it records: nothing else to tap.
                } else if model.isRecording {
                    if !sideways {
                        Text("Tap to stop", bundle: .module)
                            .textStyle(.hand)
                            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                            .foregroundStyle(CameraPalette.cream)
                            .turned(bar.tapToStop, turn, alignment: .top, direction: direction)
                    }
                    RecordButton(model: model)
                        .turned(bar.shutter(92), turn, direction: direction)
                } else {
                    ModeSwitch(mode: $model.mode, showsSlowMo: !model.slowRates.isEmpty, isVertical: sideways)
                        .turned(bar.modeSwitch, turn, alignment: sideways ? .center : .top, direction: direction)
                    if let lastCapture {
                        LastCaptureButton(capture: lastCapture)
                            .turned(bar.lastCapture, turn, direction: direction)
                    }
                    FlipButton { Task { await model.flip() } }
                        .turned(bar.flip, turn, direction: direction)
                    if model.needsRotation {
                        RotateReason(format: model.format, mode: model.mode, lines: sideways ? 3 : 1)
                            .turned(bar.rotateReason, turn, alignment: sideways ? .top : .bottom, direction: direction)
                    }
                }
            }
            .id(turnIdentity)
            .transition(.opacity)
            .environment(\.layoutDirection, .leftToRight)
        }
    }

    /// VoiceOver on the dimmed shutter (U07).
    private var rotateHint: Text {
        // A photo isn't recorded: the line under its shutter (rev-capture).
        if model.mode == .photo { return RotateReason.text(.photo, model.format) }
        return model.format == .landscape
            ? Text("Turn your phone sideways to record 16:9.", bundle: .module, comment: "Camera (U07): VoiceOver hint on the dimmed shutter while the phone is upright and 16:9 is picked")
            : Text("Turn your phone upright to record \(model.format.label).", bundle: .module, comment: "Camera (U07): VoiceOver hint on the dimmed shutter while the phone is sideways, e.g. 'Turn your phone upright to record 9:16.'")
    }
}

// MARK: - Pieces

/// 40 pt round control over the preview.
private struct RoundButton: View {
    let icon: Icon
    let label: Text
    let id: String
    var isOn: Bool?
    /// Says more than on or off (the flash's Auto).
    var value: Text?
    /// On shows as a coral disc (TX04's Effects).
    var highlights = false
    let action: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    private var scrim: Color {
        if highlights, isOn == true { return CameraPalette.coral }
        return contrast == .increased ? CameraPalette.controlScrimIncreased : CameraPalette.controlScrim
    }

    var body: some View {
        Button(action: action) {
            icon.image
                .frame(width: 24, height: 24)
                .foregroundStyle(CameraPalette.cream)
                .frame(width: 40, height: 40)
                .background(scrim, in: Circle())
                .frame(width: Size.minimumTapTarget, height: Size.minimumTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(-2)
        .accessibilityLabel(label)
        .accessibilityValue(value ?? isOn.map { $0 ? Text("On", bundle: .module) : Text("Off", bundle: .module) } ?? Text(verbatim: ""))
        .accessibilityIdentifier(id)
    }
}

/// The latest moment and how to open it (DG.1).
struct LastCapture {
    var image: UIImage?
    var open: () -> Void
}

/// U01: the last moment in an uneven cream frame; a tap closes the camera and opens it.
private struct LastCaptureButton: View {
    let capture: LastCapture

    var body: some View {
        Button(action: capture.open) {
            ZStack {
                CameraPalette.cream.opacity(0.16)
                if let image = capture.image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .frame(width: 50, height: 50)
            .clipShape(ThumbnailBlob())
            .overlay { ThumbnailBlob().stroke(CameraPalette.cream, lineWidth: 2) }
            .frame(width: Size.minimumTapTarget + 8, height: Size.minimumTapTarget + 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Last moment", bundle: .module, comment: "Camera (U01): VoiceOver label of the last capture's thumbnail, which opens it"))
        .accessibilityIdentifier("camera.lastCapture")
    }
}

private struct FlipButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Icon.glyphFlip.image
                .frame(width: 24, height: 24)
                .foregroundStyle(CameraPalette.cream)
                .frame(width: 48, height: 48)
                .background(CameraPalette.cream.opacity(0.16), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Switch camera", bundle: .module))
        .accessibilityIdentifier("camera.flip")
    }
}

/// 84 pt ring with a cream (photo) or coral (video) disk. A tap is the shutter; held past `CameraModel.holdDelay` it
/// records a video until let go (plan-5 P1.1), the ring filling up to the minute as the stop button's does.
private struct ShutterButton: View {
    let model: CameraModel
    let tap: () -> Void
    @State private var press: Task<Void, Never>?
    @State private var held = false
    /// The finger went off the shutter before the hold began: nothing is taken.
    @State private var slidOff = false
    /// Reset by SwiftUI also when the touch is cancelled, so a hold always ends.
    @GestureState private var pressing = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        TimelineView(.periodic(from: .now, by: model.isHoldRecording ? 0.1 : 3600)) { context in
            ZStack {
                Circle().strokeBorder(CameraPalette.cream, lineWidth: 4)
                if model.isHoldRecording {
                    Circle()
                        .trim(from: 0, to: model.recordingProgress(at: context.date))
                        .stroke(CameraPalette.coral, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(2)
                }
                Circle()
                    .fill(model.mode == .photo && !model.isHoldRecording ? CameraPalette.cream : CameraPalette.coral)
                    .frame(width: 66, height: 66)
                    .scaleEffect(model.isHoldRecording ? 0.8 : 1)
            }
            .frame(width: 84, height: 84)
            .contentShape(Circle())
            // Dimmed as a disabled button is.
            .opacity(isEnabled ? 1 : 0.5)
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($pressing) { _, pressing, _ in pressing = true }
                .onChanged { value in
                    // A finger that slides off before the hold began takes nothing (20 pt of slack past the ring, as
                    // system buttons allow); once recording, it may wander.
                    if !held, hypot(value.location.x - 42, value.location.y - 42) > 62 { slidOff = true; press?.cancel() }
                }
                .onEnded { _ in
                    if !held, !slidOff { press?.cancel(); tap() }
                }
        )
        .onChange(of: pressing) { _, isPressing in
            if isPressing {
                slidOff = false
                press = Task {
                    try? await Task.sleep(for: CameraModel.holdDelay)
                    guard !Task.isCancelled, !slidOff else { return }
                    held = true
                    // Its own task: letting go cancels the timer, never the recording.
                    Task { await model.holdBegan() }
                }
            } else {
                // Let go, or the touch was cancelled: the timer stops, and a held recording stops with it.
                press?.cancel()
                press = nil
                if held { Task { await model.holdEnded() } }
                held = false
            }
        }
        .onDisappear {
            // Gone mid-touch: no hold starts later, and one under way stops.
            press?.cancel()
            press = nil
            if held { Task { await model.holdEnded() } }
            held = false
        }
        .animation(.easeOut(duration: 0.15), value: model.isHoldRecording)
        .accessibilityElement()
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(model.mode == .photo ? Text("Take photo", bundle: .module) : Text("Record video", bundle: .module))
        .accessibilityAction { tap() }
        .accessibilityActions {
            // The held video without holding: started here, stopped with the Stop button.
            if model.mode == .photo {
                Button { Task { await model.recordVideo() } } label: { Text("Record video", bundle: .module) }
            }
        }
        .accessibilityIdentifier("camera.shutter")
    }
}

/// C03: 92 pt stop button with a ring that fills up to the limit.
private struct RecordButton: View {
    let model: CameraModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { context in
            let progress = model.recordingProgress(at: context.date)
            Button { Task { await model.shutter() } } label: {
                ZStack {
                    Circle()
                        .stroke(CameraPalette.cream.opacity(0.35), lineWidth: 4)
                        .frame(width: 88, height: 88)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(CameraPalette.coral, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 88, height: 88)
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(CameraPalette.coral)
                        .frame(width: 32, height: 32)
                }
                .frame(width: 92, height: 92)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Stop recording", bundle: .module))
            .accessibilityIdentifier("camera.stop")
        }
    }
}

/// C03 timer: elapsed / limit, no countdown pressure.
private struct RecordingPill: View {
    let model: CameraModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            HStack(spacing: 9) {
                Circle().fill(CameraPalette.cream).frame(width: 9, height: 9)
                Text(model.recordingLabel(at: context.date))
                    .textStyle(.cameraTimer)
                    .monospacedDigit()
                    .foregroundStyle(CameraPalette.cream)
            }
            .padding(.leading, 16)
            .padding(.trailing, 21)
            .frame(height: 36)
            .background(CameraPalette.recording, in: Capsule())
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text("Recording", bundle: .module))
            .accessibilityValue(Text(model.recordingLabel(at: context.date)))
            .accessibilityIdentifier("camera.timer")
        }
    }
}

/// PHOTO / VIDEO with a coral dot under the active one.
private struct ModeSwitch: View {
    @Binding var mode: CameraSettings.Mode
    /// N23 (SM01): Slow-mo third, on iPhones that film 120 fps or more.
    var showsSlowMo = false
    /// Sideways (U04): one over the other in the shutter's column, without the dot.
    var isVertical = false

    /// As in the design: labels start 90 pt apart in a centred 160 pt row.
    var body: some View {
        if isVertical {
            VStack(spacing: 0) {
                item(.photo, CameraSettings.Mode.photo.label, id: "camera.mode.photo")
                item(.video, CameraSettings.Mode.video.label, id: "camera.mode.video")
                if showsSlowMo { item(.slowMo, CameraSettings.Mode.slowMo.label, id: "camera.mode.slowMo") }
            }
        } else {
            HStack(alignment: .top, spacing: 0) {
                item(.photo, CameraSettings.Mode.photo.label, id: "camera.mode.photo")
                    // A long word still keeps its distance from the next; inside the 90 pt in English.
                    .padding(.trailing, 16)
                    .frame(minWidth: 90, alignment: .leading)
                item(.video, CameraSettings.Mode.video.label, id: "camera.mode.video")
                if showsSlowMo {
                    item(.slowMo, CameraSettings.Mode.slowMo.label, id: "camera.mode.slowMo")
                        .padding(.leading, 28)
                }
            }
            .frame(minWidth: 160, alignment: .leading)
        }
    }

    private func item(_ value: CameraSettings.Mode, _ title: Text, id: String) -> some View {
        Button { mode = value } label: {
            VStack(spacing: 4) {
                title
                    .textStyle(.cameraMode)
                    .foregroundStyle(CameraPalette.cream.opacity(mode == value ? 1 : 0.5))
                    // Long translations keep the whole word: the bar has the room.
                    .fixedSize()
                if !isVertical {
                    Circle()
                        .fill(CameraPalette.coral)
                        .frame(width: 5, height: 5)
                        .opacity(mode == value ? 1 : 0)
                }
            }
            // Sideways each row spans the column (§V18).
            .frame(minWidth: isVertical ? 124 : nil, minHeight: Size.minimumTapTarget, alignment: isVertical ? .center : .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(mode == value ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

/// SM01: "240 fps" in sun on a dark pill; a tap switches to the camera's other rate.
private struct SlowRateChip: View {
    let rate: Int
    let switches: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("\(rate) fps", bundle: .module, comment: "Camera (SM01): the slow-motion rate chip, e.g. '240 fps'")
                .textStyle(TextStyle(.body, size: 15, weight: 800, relativeTo: .subheadline, maximumScale: 1.3))
                .monospacedDigit()
                .foregroundStyle(Color(hex: 0xFFD166))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: 96, height: 36)
                .background(CameraPalette.background.opacity(0.7), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(switches)
        .accessibilityLabel(Text("Slow-motion rate", bundle: .module))
        .accessibilityValue(Text("\(rate) fps", bundle: .module))
        .accessibilityHint(switches ? Text("Switches between 120 and 240 frames a second", bundle: .module) : Text(verbatim: ""))
        .accessibilityIdentifier("camera.slowRate")
    }
}

/// C02: the short button (N10), 10 s / 30 s / 60 s.
private struct DurationPicker: View {
    @Binding var selection: CameraSettings.VideoLength
    let lengths: [CameraSettings.VideoLength]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(lengths, id: \.self) { length in
                Button { selection = length } label: {
                    Text(length.label)
                        .textStyle(.cameraChip)
                        .foregroundStyle(selection == length ? CameraPalette.chipText : CameraPalette.cream)
                        .frame(minWidth: 52, minHeight: 28)
                        .background(
                            selection == length ? AnyShapeStyle(CameraPalette.cream) : AnyShapeStyle(CameraPalette.background.opacity(0.5)),
                            in: Capsule()
                        )
                        .frame(minHeight: Size.minimumTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == length ? .isSelected : [])
                .accessibilityIdentifier("camera.length.\(length.rawValue)")
            }
        }
        .padding(.vertical, -8)
    }
}

/// C01s: mint hand-cut chip with a coral star; P8.8 GG02 says which moment is captured again in it.
private struct SurpriseChip: View {
    var title = Text("A little surprise", bundle: .module)
    var id = "camera.surprise"

    var body: some View {
        HStack(spacing: 8) {
            Icon.markStarSmall.image
                .resizable()
                .frame(width: 16, height: 16)
                .foregroundStyle(CameraPalette.star)
            title
                .textStyle(.hand)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .foregroundStyle(CameraPalette.chipText)
        }
        .padding(.leading, 14)
        .padding(.trailing, 14)
        .frame(minHeight: 34)
        .background(ChipBlob().fill(CameraPalette.chip))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }
}

/// C05 and C13: a note card over the preview, above the controls.
private struct CameraNote: View {
    let icon: Icon
    let text: Text
    let id: String
    /// Said by VoiceOver as the note comes up: a shutter tap that came to nothing.
    var announcement: String?

    init(icon: Icon, text: Text, id: String, announcement: String? = nil) {
        self.icon = icon
        self.text = text
        self.id = id
        self.announcement = announcement
    }

    init(_ notice: CameraNotice) {
        switch notice {
        case .microphoneOff:
            self.init(icon: .glyphMute, text: Text("Videos will be silent. Turn on the microphone in iOS Settings to add sound.", bundle: .module), id: "camera.notice")
        case .lowStorage:
            self.init(
                icon: .glyphInfo, text: Text("Not enough space to record. Free up some space on this iPhone and try again.", bundle: .module), id: "camera.notice",
                announcement: String(appLocalized: "Not enough space to record. Free up some space on this iPhone and try again.", bundle: .module)
            )
        case .interrupted(.anotherApp):
            self.init(icon: .glyphInfo, text: Text("The camera is busy with a call or another app. It comes back on its own.", bundle: .module), id: "camera.notice")
        case .interrupted(.tooWarm):
            self.init(icon: .glyphInfo, text: Text("This iPhone is too warm for the camera right now. It comes back once it cools down.", bundle: .module), id: "camera.notice")
        case .interrupted:
            self.init(icon: .glyphInfo, text: Text("The camera paused for a moment. It comes back on its own.", bundle: .module), id: "camera.notice")
        case .unavailable:
            self.init(icon: .glyphInfo, text: Text("The camera isn't available right now. Close and try again in a moment.", bundle: .module), id: "camera.notice")
        case .captureFailed:
            self.init(
                icon: .glyphInfo, text: Text("That one didn't come out. Try again.", bundle: .module), id: "camera.notice",
                announcement: String(appLocalized: "That one didn't come out. Try again.", bundle: .module)
            )
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            icon.image
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            text
                .textStyle(.cameraNote)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(CameraPalette.cream)
        .padding(.leading, 14)
        .padding(.trailing, 16)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .background(CameraPalette.background.opacity(0.88), in: HandCutCard(cornerRadius: 18))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
        .onChange(of: announcement, initial: true) { _, announcement in
            if let announcement { AccessibilityNotification.Announcement(announcement).post() }
        }
    }
}

/// Hosts an engine's preview layer; with `gestures`, it takes taps, long presses and pinches (P1).
struct CameraPreview: UIViewRepresentable {
    let engine: any CaptureEngine
    let position: CameraPosition
    var gestures: Gestures?

    func makeUIView(context _: Context) -> PreviewView { PreviewView() }

    func updateUIView(_ view: PreviewView, context _: Context) {
        view.host(engine, position)
        view.gestures = gestures
    }

    final class PreviewView: UIView {
        private var hosted: CALayer?
        private var hostedPosition: CameraPosition?
        var previewLayer: CALayer? { hosted }
        var gestures: Gestures? {
            didSet { if (gestures == nil) != (oldValue == nil) { installGestures() } }
        }
        private var recognizers: [UIGestureRecognizer] = []

        func host(_ engine: any CaptureEngine, _ position: CameraPosition) {
            guard position != hostedPosition else { return }
            hostedPosition = position
            let layer = engine.previewLayer(for: position)
            // On a swap the other preview may already have taken this view's old layer.
            if let hosted, hosted.superlayer === self.layer { hosted.removeFromSuperlayer() }
            hosted = layer
            if let layer {
                self.layer.addSublayer(layer)
                fadeInWhenRunning(layer)
            }
            setNeedsLayout()
        }

        private var started: (any NSObjectProtocol)?

        /// The camera's own preview inside what the engine hands over; nil in the simulator.
        static func cameraLayer(_ layer: CALayer?) -> AVCaptureVideoPreviewLayer? {
            (layer as? CameraPreviewContainer)?.preview ?? layer as? AVCaptureVideoPreviewLayer
        }

        /// B1 (Andrew, 2026-12-05): a camera that is still starting shows its picture with a short fade, not a jump.
        private func fadeInWhenRunning(_ layer: CALayer) {
            stopWaiting()
            guard let session = Self.cameraLayer(layer)?.session, !session.isRunning else {
                layer.opacity = 1
                return
            }
            layer.opacity = 0
            started = NotificationCenter.default.addObserver(forName: AVCaptureSession.didStartRunningNotification, object: session, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.fadeIn(after: 0.12) }
            }
            // Started between the check and the observer: it would never say so.
            if session.isRunning { fadeIn(after: 0.12) }
            // Started meanwhile, or never says so: the picture shows anyway.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.fadeIn(after: 0) }
        }

        private func fadeIn(after delay: CFTimeInterval) {
            stopWaiting()
            guard let hosted, hosted.opacity == 0 else { return }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            // The first frames land a moment after the session starts.
            fade.beginTime = CACurrentMediaTime() + delay
            fade.duration = 0.4
            fade.fillMode = .backwards
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            hosted.opacity = 1
            hosted.add(fade, forKey: "fadeIn")
        }

        private func stopWaiting() {
            if let started { NotificationCenter.default.removeObserver(started) }
            started = nil
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            hosted?.frame = bounds
            CATransaction.commit()
        }

        private func installGestures() {
            recognizers.forEach(removeGestureRecognizer)
            recognizers = []
            guard gestures != nil else { return }
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
            let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed))
            press.minimumPressDuration = 0.6
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
            tap.require(toFail: press)
            [tap, press, pinch].forEach(addGestureRecognizer)
            recognizers = [tap, press, pinch]
        }

        /// Only inside the format's frame, where the picture is.
        override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard recognizers.contains(recognizer) else { return super.gestureRecognizerShouldBegin(recognizer) }
            guard let area = gestures?.activeArea else { return gestures != nil }
            return area.contains(recognizer.location(in: self))
        }

        @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
            let point = recognizer.location(in: self)
            gestures?.tap(devicePoint(point), point)
        }

        @objc private func pressed(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began else { return }
            let point = recognizer.location(in: self)
            gestures?.press(devicePoint(point), point)
        }

        @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
            switch recognizer.state {
            case .changed: gestures?.pinch(Double(recognizer.scale), false)
            case .ended, .cancelled, .failed: gestures?.pinch(Double(recognizer.scale), true)
            default: break
            }
        }
    }
}

// MARK: - Model helpers for the views

extension CameraModel {
    /// 0...1 of the video limit.
    func recordingProgress(at date: Date) -> CGFloat {
        guard case let .recording(startedAt?) = phase else { return 0 }
        return CGFloat(min(1, max(0, date.timeIntervalSince(startedAt) / Double(recordingLength.rawValue))))
    }

    /// "00:07 / 00:10".
    func recordingLabel(at date: Date) -> String {
        guard case let .recording(startedAt?) = phase else { return "" }
        let limit = recordingLength.rawValue
        let elapsed = min(limit, max(0, Int(date.timeIntervalSince(startedAt))))
        return "\(Self.clock(elapsed)) / \(Self.clock(limit))"
    }

    private static func clock(_ seconds: Int) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 2)).locale(AppLanguage.shared.locale))
    }
}

extension CameraSettings.VideoLength {
    /// "10s": the system's narrow unit style, localized by Foundation.
    var label: String {
        duration.formatted(.units(allowed: [.seconds], width: .narrow).locale(AppLanguage.shared.locale))
    }
}
