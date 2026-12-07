import CoreImage
import DesignSystem
import Persistence
import SwiftUI

extension VideoLookKind {
    /// Its name, as the tiles, the chips and the card say it.
    var name: Text {
        switch self {
        case .none: Text("None", bundle: .module)
        case .oldFilm: Text("Old film", bundle: .module, comment: "Look (FX01): sepia, grain, scratches, a light flicker")
        case .faded: Text("Faded", bundle: .module, comment: "Look (FX01): soft, washed-out colours")
        case .warm: Text("Warm", bundle: .module, comment: "Look (FX01): warmer colours")
        case .cold: Text("Cold", bundle: .module, comment: "Look (FX01): cooler colours")
        case .blackAndWhite: Text("Black and white", bundle: .module, comment: "Look (FX01)")
        case .punchy: Text("Punchy", bundle: .module, comment: "Look (FX01): stronger colours and contrast")
        }
    }
}

/// FX01/FX02: the looks as tiles of the picture itself, the one on in coral, and its strength under them.
/// Every change shows at once in what's behind.
struct LookPicker: View {
    @Binding var look: VideoLook?
    /// A frame of what the look goes on; the tiles show it in each look.
    let picture: UIImage?
    /// The movie editor's panel: smaller tiles, the strength on one line.
    var compact = false
    /// True when a strength drag starts, false when it ends.
    var changing: (Bool) -> Void = { _ in }
    @State private var tiles: [VideoLookKind: UIImage] = [:]

    private var kind: VideoLookKind { look?.kind ?? .none }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(VideoLookKind.allCases, id: \.self) { tile($0) }
                }
                .padding(.horizontal, 20)
            }
            .accessibilityIdentifier("look.tiles")
            if kind != .none, compact {
                HStack(spacing: 12) {
                    Text("Strength", bundle: .module)
                        .textStyle(.rowCaption)
                    strengthSlider
                    Text((look?.strength ?? VideoLook.defaultStrength), format: .percent.precision(.fractionLength(0)))
                        .textStyle(.rowCaption)
                        .monospacedDigit()
                        .frame(minWidth: 36, alignment: .trailing)
                }
                .foregroundStyle(ColorToken.textPrimary.color)
                .padding(.horizontal, 20)
                .padding(.top, 12)
            } else if kind != .none {
                HStack {
                    Text("Strength", bundle: .module, comment: "Look (FX01): how strong the look is")
                        .textStyle(.rowTitle)
                    Spacer()
                    Text((look?.strength ?? VideoLook.defaultStrength), format: .percent.precision(.fractionLength(0)))
                        .textStyle(.rowCaption)
                        .monospacedDigit()
                }
                .foregroundStyle(ColorToken.textPrimary.color)
                .padding(.horizontal, 20)
                .padding(.top, 20)
                strengthSlider
                    .padding(.horizontal, 20)
                .padding(.top, 10)
            }
        }
        .task(id: picture.map(ObjectIdentifier.init)) { await makeTiles() }
    }

    private var strengthSlider: some View {
        LevelSlider(value: Binding(
            get: { look?.strength ?? VideoLook.defaultStrength },
            // At zero the look would go and the slider with it, mid-drag.
            set: { look = VideoLook(kind: kind, strength: max($0, 0.05)) }
        ), changing: changing)
        .accessibilityLabel(Text("Strength", bundle: .module))
        .accessibilityIdentifier("look.strength")
    }

    private func tile(_ tileKind: VideoLookKind) -> some View {
        let isOn = tileKind == kind
        return Button {
            look = tileKind == .none ? nil : VideoLook(kind: tileKind, strength: look?.strength ?? VideoLook.defaultStrength)
        } label: {
            VStack(spacing: compact ? 4 : 8) {
                Group {
                    if let image = tiles[tileKind] {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        ColorToken.surfaceChip.color
                    }
                }
                .frame(width: compact ? 50 : 66, height: compact ? 56 : 80)
                .clipShape(HandCutCard(cornerRadius: 12, wobble: 1.5))
                .overlay {
                    if isOn { HandCutCard(cornerRadius: 12, wobble: 1.5).stroke(ColorToken.actionCoral.color, lineWidth: 3) }
                }
                tileKind.name
                    .textStyle(compact ? (isOn ? .cardBackSmall : .rowCaption) : isOn ? .reviewChipOn : .reviewChip)
                    .foregroundStyle(isOn ? ColorToken.actionCoral.color : ColorToken.textPrimary.color)
                    .lineLimit(1)
                    .fixedSize()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tileKind.name)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier("look.\(tileKind.rawValue)")
    }

    private func makeTiles() async {
        guard let cgImage = picture?.cgImage else { return }
        let made = await Task.detached(priority: .userInitiated) { () -> [VideoLookKind: UIImage] in
            let source = CIImage(cgImage: cgImage)
            let scale = 200 / max(source.extent.width, source.extent.height, 1)
            let small = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let context = CIContext()
            var made: [VideoLookKind: UIImage] = [:]
            for kind in VideoLookKind.allCases {
                let image = LookFilter.apply(VideoLook(kind: kind), to: small, at: 0.5)
                if let out = context.createCGImage(image, from: image.extent) { made[kind] = UIImage(cgImage: out) }
            }
            return made
        }.value
        tiles = made
    }
}

/// FX02: Look over Review or Edit moment, the change showing behind it at once.
struct LookSheet: View {
    @Binding var look: VideoLook?
    let picture: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Look", bundle: .module)
                .textStyle(.sheetTitle)
                .foregroundStyle(ColorToken.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 20)
                .padding(.top, 28)
                .padding(.bottom, 16)
            LookPicker(look: $look, picture: picture)
            Text("The original stays as it was: the look is drawn over it, and None takes it off.", bundle: .module, comment: "Look (FX02): under the strength")
                .textStyle(.rowCaption)
                .foregroundStyle(ColorToken.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.top, 18)
            Spacer(minLength: 0)
        }
        .presentationDetents([.height(340)])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
        .presentationBackground(ColorToken.surfaceSheet.color)
        // The picture behind stays clear: the look shows on it as it changes.
        .presentationBackgroundInteraction(.enabled(upThrough: .height(340)))
    }
}
