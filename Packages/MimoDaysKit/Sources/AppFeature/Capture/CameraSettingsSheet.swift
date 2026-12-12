import Core
import DesignSystem
import Persistence
import SwiftUI

/// The camera's ••• sheet: the S03 camera settings without leaving the camera (Andrew, 2026-11-13).
struct CameraSettingsSheet: View {
    @Binding var settings: CameraSettings
    /// The rear lenses this phone can use; the choice shows with more than one.
    var lenses: [BackLens] = []
    /// A lens tap, also on the chosen one (it may have been pinched away from).
    var chooseLens: (BackLens) -> Void = { _ in }
    /// P3.3: both cameras record narrower than the size right now.
    var reducedWidth: Int32?
    var reducedFrameRate: Int?
    /// The phone films with both cameras: the selfie camera can be switched off (N30).
    var hasSelfie = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    section(Text("Format", bundle: .module, comment: "Camera ••• sheet: section title over the 9:16 / 16:9 / 1:1 choice")) {
                        SegmentedControl(selection: $settings.format, options: CaptureFormat.allCases) { Text(verbatim: $0.label) }
                            .accessibilityIdentifier("cameraSettings.format")
                    }
                    section(Text("Flash", bundle: .module)) {
                        SegmentedControl(selection: $settings.flash, options: FlashMode.allCases) { $0.label }
                            .accessibilityIdentifier("cameraSettings.flash")
                    }
                    if lenses.count > 1 {
                        section(Text("Back camera", bundle: .module, comment: "Camera ••• sheet: section title over the rear lens choice")) {
                            SegmentedControl(selection: Binding(get: { settings.backLens }, set: chooseLens), options: lenses, fitsLabels: true) { $0.label }
                                .accessibilityIdentifier("cameraSettings.lens")
                        }
                    }
                    if hasSelfie {
                        toggle(Text("Selfie camera", bundle: .module, comment: "Camera ••• sheet (N30): off, photos and videos are taken with the main camera alone"), isOn: $settings.usesSelfie, id: "cameraSettings.selfieCamera")
                            .padding(.vertical, 12)
                            .background(ColorToken.surfaceCard.color, in: HandCutCard())
                            .padding(.top, 12)
                    }
                    let showsSelfie = settings.usesSelfie || !hasSelfie
                    // H.8: halves split the frame across its long side; 1:1 has the window only.
                    if showsSelfie, settings.format != .square {
                        section(Text("Layout", bundle: .module, comment: "Camera and viewer ••• menus (H.8): the selfie in its window, or both cameras in halves")) {
                            SegmentedControl(selection: $settings.arrangement, options: PiPLayout.Arrangement.allCases) { $0.label }
                                .accessibilityIdentifier("cameraSettings.arrangement")
                        }
                    }
                    if showsSelfie, settings.arrangement == .window || settings.format == .square {
                    section(Text("Selfie window", bundle: .module)) {
                        SegmentedControl(selection: $settings.selfieWindow.corner, options: CameraSettings.SelfieWindow.Corner.allCases, fitsLabels: true) {
                            Text($0.title)
                        }
                        .accessibilityIdentifier("cameraSettings.corner")
                        SegmentedControl(selection: $settings.selfieWindow.scale, options: CameraSettings.SelfieWindow.Scale.allCases) { Text($0.title) }
                            .accessibilityIdentifier("cameraSettings.size")
                    }
                    }
                    section(Text("Opens in", bundle: .module)) {
                        SegmentedControl(selection: $settings.opensIn, options: CameraSettings.Mode.openings) { $0.label }
                    }
                    section(Text("Video length", bundle: .module)) {
                        SegmentedControl(selection: $settings.videoLength, options: settings.lengths) {
                            Text($0.settingsLabel)
                        }
                    }
                    section(shortButtonTitle) {
                        SegmentedControl(selection: $settings.shortLength, options: CameraSettings.VideoLength.shortOnes) {
                            Text($0.settingsLabel)
                        }
                    }
                    // X02.
                    section(Text("Video size", bundle: .module, comment: "Section over High / Balanced / Compact (P3.4)")) {
                        VideoSizePicker(size: $settings.videoSize, reducedWidth: reducedWidth)
                    }
                    section(frameRateTitle) {
                        FrameRatePicker(rate: $settings.videoFrameRate, reducedRate: reducedFrameRate)
                    }
                    VStack(spacing: 0) {
                        toggle(Text("Record sound", bundle: .module), isOn: $settings.recordsSound, id: "cameraSettings.sound")
                        Rectangle().fill(ColorToken.separator.color).frame(height: 1).padding(.leading, 16)
                        toggle(Text("Shutter sound", bundle: .module), detail: Text("In silent mode, photos never make a sound.", bundle: .module), isOn: $settings.cameraSounds, id: "cameraSettings.shutter")
                    }
                    .background(ColorToken.surfaceCard.color, in: HandCutCard())
                    .padding(.top, 12)
                }
                .padding(.horizontal, Spacing.screenMargin)
                .padding(.top, 8)
            }
            .background(ColorToken.surfaceSheet.color.ignoresSafeArea())
            .navigationTitle(Text("Camera", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Text("Done", bundle: .module) }
                        .accessibilityIdentifier("cameraSettings.done")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func section(_ title: Text, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            title
                .textStyle(.labelCaps)
                .foregroundStyle(ColorToken.textSecondary.color)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(.top, 8)
    }

    private func toggle(_ title: Text, detail: Text? = nil, isOn: Binding<Bool>, id: String) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                title
                    .textStyle(.rowTitle)
                    .foregroundStyle(ColorToken.textPrimary.color)
                if let detail {
                    detail
                        .textStyle(.meta)
                        .foregroundStyle(ColorToken.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(ColorToken.actionCoral.color)
        .padding(.horizontal, 16)
        .padding(.vertical, detail == nil ? 0 : 10)
        .frame(minHeight: 52)
        .accessibilityIdentifier(id)
    }
}

extension CameraSettings.Mode {
    var label: Text {
        switch self {
        case .photo: Text("Photo", bundle: .module)
        case .video: Text("Video", bundle: .module)
        case .slowMo: Text("Slow-mo", bundle: .module, comment: "Camera mode (SM01): slow motion, one camera at 120 or 240 frames a second")
        }
    }
}

/// N23: the section over 30 fps / 60 fps.
let frameRateTitle = Text("Frame rate", bundle: .module, comment: "Camera settings (N23): section over 30 fps / 60 fps for normal video")

/// N10: the section over 1 / 2 / 3 / 5 s.
let shortButtonTitle = Text("Short video button", bundle: .module, comment: "Camera settings (N10): section over 1 s / 2 s / 3 s / 5 s, the length of the camera's short video button left of 10 s")

extension CameraSettings.VideoLength {
    var settingsLabel: LocalizedStringResource {
        LocalizedStringResource("\(rawValue) s", bundle: .atURL(Bundle.module.bundleURL))
    }
}
