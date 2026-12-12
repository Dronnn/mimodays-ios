import DesignSystem
import Persistence
import SwiftUI

/// TX04: the words, stickers, confetti and fireworks over the camera's picture (its format's frame). The picked one
/// moves and turns by hand; a tap on another picks it; a tap on a picked word types it again.
struct CameraPiecesLayer: View {
    let model: CameraModel
    /// The format's frame, in points.
    let size: CGSize
    let editWord: (UUID) -> Void
    @Environment(\.displayScale) private var displayScale

    private var pieces: CameraPieces { model.pieces }

    var body: some View {
        ZStack(alignment: .topLeading) {
            particles
            ForEach(pieces.shown.filter { !$0.kind.fillsTheFrame && $0.id != pieces.selectedID }) { piece in
                still(piece)
            }
            if let selected = pieces.selected {
                PieceHandle(
                    piece: selected, size: size, tapped: selected.kind == .text ? { editWord(selected.id) } : nil
                ) { placement in
                    pieces.place(selected.id, placement, at: model.pieceSeconds)
                } letGo: {
                    pieces.select(nil)
                }
            }
        }
        .frame(width: size.width, height: size.height)
    }

    /// A piece not picked: as it will be filmed; a tap picks it.
    @ViewBuilder
    private func still(_ piece: MoviePlan.Overlay) -> some View {
        if let image = OverlayArt.image(piece, unit: min(size.width, size.height) / 402 * displayScale) {
            Image(decorative: image, scale: displayScale)
                .rotationEffect(.degrees(piece.rotation))
                .position(x: piece.centerX * size.width, y: piece.centerY * size.height)
                .onTapGesture { pieces.select(piece.id) }
                .accessibilityElement()
                .accessibilityLabel(piece.kind == .text ? Text(verbatim: piece.text) : piece.sticker?.title ?? Text(verbatim: ""))
                .accessibilityAddTraits(.isButton)
        }
    }

    /// Confetti and fireworks as they'll be filmed: from where the recording is, or round and round before it.
    private var particles: some View {
        let effects = pieces.shown.filter(\.kind.fillsTheFrame)
        return TimelineView(.animation(minimumInterval: 1 / 30, paused: effects.isEmpty)) { context in
            Canvas { canvas, area in
                let seconds = model.recordingSeconds(at: context.date)
                for piece in effects {
                    let time = seconds.map { $0 - piece.start } ?? context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: OverlayArt.effectRound)
                    guard time >= 0, time < piece.duration else { continue }
                    // Drawn at half size: it moves too fast to tell, and every frame is drawn anew.
                    let half = CGSize(width: area.width / 2, height: area.height / 2)
                    guard let image = OverlayArt.particles(piece.kind, time: time, length: piece.duration, size: half, seed: piece.seed) else { continue }
                    canvas.draw(Image(decorative: image, scale: 1), in: CGRect(origin: .zero, size: area))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// TX04's tray over the bottom of the picture: what a tap adds, and Remove for the picked one.
struct CameraPiecesTray: View {
    let model: CameraModel
    let addWord: () -> Void
    @Environment(\.displayScale) private var displayScale

    static let height: CGFloat = 112 + 8 + CameraLookRow.height
    private static let removeID = "remove"

    private var pieces: CameraPieces { model.pieces }

    var body: some View {
        VStack(spacing: 8) {
            Text("Tap to add · drag, two fingers to turn and resize", bundle: .module, comment: "TX04: the hint over the camera's tray of words, stickers and effects")
                .textStyle(TextStyle(.body, size: 13, weight: 700, relativeTo: .footnote, maximumScale: 1.2))
                .foregroundStyle(CameraPalette.cream)
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .padding(.horizontal, 14)
                .frame(height: 26)
                .frame(maxWidth: .infinity)
                .background(CameraPalette.controlScrim, in: Capsule())
            CameraLookRow(look: Binding { model.look } set: { model.look = $0 })
            ScrollViewReader { scroller in
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        if pieces.selected != nil {
                            item(Text("Remove", bundle: .module), id: "camera.pieces.remove") {
                                Icon.glyphTrash.image.resizable().frame(width: 22, height: 22).foregroundStyle(CameraPalette.cream)
                            } action: {
                                if let id = pieces.selectedID { pieces.remove(id, at: model.pieceSeconds) }
                            }
                            .id(Self.removeID)
                        }
                        item(Text("Text", bundle: .module), id: "camera.pieces.text") {
                            Text(verbatim: "Aa")
                                .textStyle(TextStyle(.heading, size: 20, weight: 700, relativeTo: .title3, maximumScale: 1))
                                .foregroundStyle(CameraPalette.cream)
                        } action: {
                            addWord()
                        }
                        ForEach(OverlaySticker.allCases, id: \.self) { sticker in
                            item(sticker.title, id: "camera.pieces.\(sticker)") {
                                if let image = OverlayArt.sticker(sticker, side: 28 * displayScale) {
                                    Image(decorative: image, scale: displayScale)
                                }
                            } action: {
                                pieces.add(.sticker, sticker: sticker, at: model.pieceSeconds)
                            }
                        }
                        effect(.confetti, Text("Confetti", bundle: .module))
                        effect(.fireworks, Text("Fireworks", bundle: .module))
                        ForEach([OverlayKind.sparklers, .snow, .hearts], id: \.self) { kind in
                            effect(kind, kind.effectName)
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .scrollIndicators(.hidden)
                .padding(.vertical, 6)
                .background(CameraPalette.background.opacity(0.72), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                // Remove leads the row: a piece picked with the row scrolled to the effects brings it into view (Andrew's
                // device, 2026-12-07: the trash showed once and never again).
                .onChange(of: pieces.selectedID) { _, picked in
                    guard picked != nil else { return }
                    withAnimation(.easeInOut(duration: 0.2)) { scroller.scrollTo(Self.removeID, anchor: .leading) }
                }
            }
        }
        .frame(height: Self.height)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera.pieces")
    }

    /// An effect is on or off: a tap puts it over the picture, another takes it away (Andrew's device, 2026-12-07:
    /// taps added it again and again with no sign, and nothing took them off).
    private func effect(_ kind: OverlayKind, _ title: Text) -> some View {
        let on = pieces.shown.filter { $0.kind == kind }
        return item(title, id: "camera.pieces.\(kind)", isOn: !on.isEmpty) {
            effectIcon(kind)
        } action: {
            if on.isEmpty {
                pieces.add(kind, at: model.pieceSeconds)
            } else {
                for piece in on { pieces.remove(piece.id, at: model.pieceSeconds) }
            }
        }
    }

    private func effectIcon(_ kind: OverlayKind) -> some View {
        Canvas { context, size in
            guard let image = OverlayArt.particles(kind, time: OverlayArt.previewTime(kind), length: 3, size: CGSize(width: 120, height: 120), seed: 3) else { return }
            context.draw(Image(decorative: image, scale: 1), in: CGRect(origin: .zero, size: size))
        }
        .frame(width: 30, height: 30)
    }

    private func item(
        _ title: Text, id: String, isOn: Bool = false, @ViewBuilder icon: () -> some View, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                icon()
                    .frame(width: 50, height: 40)
                    .background(Color.white.opacity(isOn ? 0.3 : 0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        if isOn { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(CameraPalette.cream, lineWidth: 2) }
                    }
                title
                    .textStyle(TextStyle(.body, size: 10, weight: 700, relativeTo: .caption2, maximumScale: 1.2))
                    .foregroundStyle(CameraPalette.cream)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: 56)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(id)
    }
}
