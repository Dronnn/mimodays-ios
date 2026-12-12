import DesignSystem
import SwiftUI

/// N2 DC02: both cameras side by side; the one tapped stays, the red button names the one that goes. The main
/// camera is picked first.
struct KeepOneCameraSheet: View {
    let main: UIImage?
    let selfie: UIImage?
    let onDelete: (CameraSplit.Camera) -> Void
    @State private var kept: CameraSplit.Camera = .main
    @State private var height: CGFloat = 520
    /// iPhone SE with Display Zoom: 320 points across.
    @State private var narrow = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Keep one camera", bundle: .module, comment: "N2 DC02: sheet title; the moment keeps the camera picked, the other is deleted")
                .textStyle(.largeSheetTitle)
                .foregroundStyle(ColorToken.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            Text("Pick the one that stays. The other goes to Recently deleted for 30 days; the words, voice note, place and mood stay.", bundle: .module)
                .textStyle(.sheetBody)
                .foregroundStyle(ColorToken.textBody.color)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
            HStack(alignment: .top, spacing: narrow ? 12 : 26) {
                option(.main, image: main, title: Text("Main camera", bundle: .module, comment: "N2 DC02: the back (main) camera's picture"))
                option(.selfie, image: selfie, title: Text("Selfie", bundle: .module, comment: "N2 DC02: the selfie camera's picture"))
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 22)
            Button {
                onDelete(kept == .main ? .selfie : .main)
                dismiss()
            } label: {
                kept == .main
                    ? Text("Delete the selfie", bundle: .module, comment: "N2 DC02: deletes the selfie, the main camera stays")
                    : Text("Delete the main camera", bundle: .module, comment: "N2 DC02: deletes the main camera, the selfie stays and fills the card")
            }
            .buttonStyle(.destructive)
            .padding(.top, 24)
            .accessibilityIdentifier("keepCamera.delete")
            Button { dismiss() } label: { Text("Cancel", bundle: .module) }
                .buttonStyle(.text)
                .padding(.top, 6)
                .accessibilityIdentifier("keepCamera.cancel")
        }
        .padding(.horizontal, 20)
        .padding(.top, 28)
        .padding(.bottom, 8)
        .onGeometryChange(for: Bool.self, of: { $0.size.width < 340 }) { narrow = $0 }
        .fittedSheet(height: $height)
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
        .presentationBackground(ColorToken.surfaceSheet.color)
    }

    private func option(_ camera: CameraSplit.Camera, image: UIImage?, title: Text) -> some View {
        let isKept = kept == camera
        return Button {
            withAnimation(.snappy) { kept = camera }
        } label: {
            VStack(spacing: 10) {
                ZStack(alignment: .topTrailing) {
                    Group {
                        if let image {
                            Image(uiImage: image).resizable().scaledToFill()
                        } else {
                            ColorToken.surfaceChip.color
                        }
                    }
                    .frame(width: narrow ? 124 : 140, height: narrow ? 165 : 186)
                    .clipShape(MemoryCardOutline())
                    .overlay { MemoryCardOutline().inset(by: 2).stroke(ColorToken.surfaceSheet.color, lineWidth: 4) }
                    .padding(5)
                    .overlay {
                        if isKept { MemoryCardOutline().stroke(ColorToken.actionCoral.color, lineWidth: 3.5) }
                    }
                    if isKept {
                        Icon.glyphCheck.image
                            .resizable()
                            .frame(width: 16, height: 16)
                            .foregroundStyle(ColorToken.textOnCoral.color)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(ColorToken.actionCoral.color))
                            .overlay(Circle().stroke(ColorToken.surfaceSheet.color, lineWidth: 2))
                            .offset(x: 8, y: -8)
                            .accessibilityHidden(true)
                    }
                }
                title
                    .textStyle(.rowTitle)
                    .foregroundStyle(isKept ? ColorToken.textPrimary.color : ColorToken.textSecondary.color)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: narrow ? 134 : 150)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isKept ? .isSelected : [])
        .accessibilityIdentifier(camera == .main ? "keepCamera.main" : "keepCamera.selfie")
    }
}
