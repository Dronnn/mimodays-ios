import DesignSystem
import Persistence
import SwiftUI

/// P15.8: the look as the live picture shows it - the screen's own colour effects over the preview, so no frame is
/// drawn again and the camera works no harder. Close to `LookFilter`, which draws the saved moment; the camera's
/// files stay as they are.
struct LiveLookModifier: ViewModifier {
    let look: VideoLookKind

    func body(content: Content) -> some View {
        let tone = tone
        // Always the same chain: a chain that comes and goes would make the preview again.
        content
            .saturation(tone.saturation)
            .contrast(tone.contrast)
            .colorMultiply(tone.tint)
            .brightness(tone.brightness)
            .overlay {
                if look == .oldFilm {
                    GeometryReader { area in
                        RadialGradient(
                            colors: [.clear, .black.opacity(0.45)], center: .center,
                            startRadius: min(area.size.width, area.size.height) * 0.35, endRadius: max(area.size.width, area.size.height) * 0.62
                        )
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }

    private struct Tone {
        var saturation = 1.0, contrast = 1.0, brightness = 0.0
        var tint = Color.white
    }

    /// `LookFilter`'s numbers at the strength a look starts with.
    private var tone: Tone {
        let s = VideoLook.defaultStrength
        return switch look {
        case .none: Tone()
        case .oldFilm: Tone(saturation: 1 - 0.85 * s, brightness: -0.02, tint: Color(red: 1, green: 0.92, blue: 0.77))
        case .faded: Tone(saturation: 1 - 0.45 * s, contrast: 1 - 0.2 * s, brightness: 0.06 * s)
        case .warm: Tone(brightness: 0.03, tint: Color(red: 1, green: 1 / (1 + 0.08 * s), blue: (1 - 0.14 * s) / (1 + 0.08 * s)))
        case .cold: Tone(brightness: 0.03, tint: Color(red: (1 - 0.12 * s) / (1 + 0.1 * s), green: 1 / (1 + 0.1 * s), blue: 1))
        case .blackAndWhite: Tone(saturation: 1 - s, contrast: 1 + 0.12 * s)
        case .punchy: Tone(saturation: 1 + 0.5 * s, contrast: 1 + 0.15 * s)
        }
    }
}

/// The looks over TX04's tray: one is always on, None at first.
struct CameraLookRow: View {
    @Binding var look: VideoLookKind

    static let height: CGFloat = 34

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(VideoLookKind.allCases, id: \.self) { kind in
                    let isOn = kind == look
                    Button { look = kind } label: {
                        kind.name
                            .textStyle(TextStyle(.body, size: 13, weight: 700, relativeTo: .footnote, maximumScale: 1.2))
                            .foregroundStyle(isOn ? CameraPalette.background : CameraPalette.cream)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 12)
                            .frame(height: Self.height)
                            .background(isOn ? CameraPalette.cream : CameraPalette.background.opacity(0.72), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                    .accessibilityIdentifier("camera.look.\(kind.rawValue)")
                }
            }
        }
        .scrollIndicators(.hidden)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Look", bundle: .module))
        .accessibilityIdentifier("camera.looks")
    }
}
