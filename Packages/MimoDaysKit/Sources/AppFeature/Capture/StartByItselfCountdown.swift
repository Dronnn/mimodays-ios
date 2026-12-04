import DesignSystem
import SwiftUI

/// N14.2 AR02: the seconds left in a coral ring over the preview, and Not now under it.
struct StartByItselfCountdown: View {
    let seconds: Int
    let total: Int
    let isVideo: Bool
    let notNow: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle().fill(CameraPalette.controlScrim)
                Circle()
                    .trim(from: 0, to: CGFloat(seconds) / CGFloat(max(total, 1)))
                    .stroke(CameraPalette.coral, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .linear(duration: 1), value: seconds)
                Text(seconds, format: .number)
                    .textStyle(TextStyle(.heading, size: 56, weight: 650, relativeTo: .largeTitle, maximumScale: 1.2))
                    .foregroundStyle(CameraPalette.cream)
                    .contentTransition(.numericText(countsDown: true))
            }
            .frame(width: 132, height: 132)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isVideo
                ? Text("Recording starts by itself", bundle: .module, comment: "N14.2: VoiceOver, the countdown before the camera records by itself; the value is the seconds left")
                : Text("Takes a photo by itself", bundle: .module, comment: "N14.2: VoiceOver, the countdown before the camera takes a photo by itself; the value is the seconds left"))
            .accessibilityValue(Text(seconds, format: .number))
            .accessibilityAddTraits(.updatesFrequently)
            Button(action: notNow) {
                Text("Not now", bundle: .module)
                    .textStyle(.reviewChip)
                    .foregroundStyle(CameraPalette.chipText)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 34)
                    .background(ReviewChipBlob().fill(CameraPalette.chip))
                    .frame(minHeight: Size.minimumTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("camera.startByItself.notNow")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera.startByItself")
    }
}
