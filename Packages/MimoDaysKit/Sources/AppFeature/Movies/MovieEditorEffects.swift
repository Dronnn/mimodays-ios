import DesignSystem
import Persistence
import SwiftUI

// MARK: - Effects panel (TX01)

/// Under the lanes on Effects: "+ Text, sticker, effect", and for the piece picked, Edit and Remove.
struct EffectsPanel: View {
    let model: MovieEditorModel
    let add: () -> Void
    let edit: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: add) {
                Text("+ Text, sticker, effect", bundle: .module, comment: "TX01: opens the sheet that adds a word, a sticker, confetti or fireworks over the movie")
            }
            .buttonStyle(PlumButtonStyle())
            .disabled(model.duration <= 0)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .accessibilityIdentifier("editor.addOver")
            if let overlay = model.selectedOverlay {
                HStack(spacing: 20) {
                    if overlay.kind == .text {
                        quiet(Text("Edit word", bundle: .module, comment: "TX01: opens the typing screen for the picked word"), id: "editor.editWord") {
                            edit(overlay.id)
                        }
                    }
                    quiet(Text("Remove", bundle: .module), id: "editor.removeOver", action: model.removeOverlay)
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.top, 4)
            }
            Text(hint)
                .textStyle(TextStyle(.body, size: 13, weight: 500, relativeTo: .footnote))
                .foregroundStyle(ColorToken.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 18)
                .padding(.top, 6)
        }
    }

    private var hint: LocalizedStringResource {
        model.selectedOverlay?.kind.fillsTheFrame == false
            ? LocalizedStringResource(
                "Drag it on the picture. Two fingers turn and resize it. Drag its ends on the lane to change its seconds.", bundle: .module,
                comment: "TX01: how a picked word or sticker is moved"
            )
            : LocalizedStringResource(
                "Each lands at the playhead for 3 seconds. Tap one on the lane to pick it; hold and drag to move it in time.", bundle: .module,
                comment: "TX01: how pieces over the movie are placed in time"
            )
    }

    private func quiet(_ title: Text, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            title
                .textStyle(TextStyle(.body, size: 14, weight: 700, relativeTo: .subheadline))
                .foregroundStyle(ColorToken.textLink.color)
                .frame(minHeight: Size.minimumTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

/// TX01's "+ Text, sticker, effect": cream words on a plum hand-cut bar.
struct PlumButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .textStyle(TextStyle(.body, size: 16, weight: 800, relativeTo: .body, maximumScale: 1.35))
            .foregroundStyle(ColorToken.mediaFrame.color)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background { Color(hex: 0x4B2938).mask { Icon.shapeButton.image.resizable() } }
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Rectangle())
    }
}

// MARK: - The piece on the stage

/// The picked word or sticker in the movie editor: drawn live on the stage (the movie under it leaves it out).
struct OverlayHandle: View {
    let model: MovieEditorModel
    let overlay: MovieOverlay
    /// The movie's frame on the stage, in points.
    let size: CGSize
    /// TX03 for a word tapped.
    let edit: (UUID) -> Void

    var body: some View {
        // A moment's own where its clip shows it.
        let piece = model.placed(overlay) ?? MoviePlan.Overlay(overlay)
        let shows = !model.isPlaying || (model.placed(overlay)?.isShown(at: model.time) ?? false)
        PieceHandle(
            piece: piece, size: size, isShown: shows, isEditing: !model.isPlaying,
            tapped: overlay.kind == .text ? { edit(overlay.id) } : nil
        ) { placement in
            // One Undo step for the whole gesture.
            model.beginOverlayChange()
            model.placeOverlay(center: placement.center, scale: placement.scale, rotation: placement.rotation)
            model.endOverlayChange()
        } letGo: {
            model.selectOverlay(nil)
        }
    }
}

/// Where a word or sticker sits on the picture: its centre (shares of the frame), size and turn (degrees, clockwise).
struct PiecePlacement: Equatable {
    var center: CGPoint
    var scale: Double
    var rotation: Double

    static let scales = 0.3...5.0

    init(center: CGPoint, scale: Double, rotation: Double) {
        self.center = CGPoint(x: min(max(center.x, 0), 1), y: min(max(center.y, 0), 1))
        self.scale = min(max(scale, Self.scales.lowerBound), Self.scales.upperBound)
        self.rotation = rotation.truncatingRemainder(dividingBy: 360)
    }

    init(_ piece: MoviePlan.Overlay) {
        self.init(center: CGPoint(x: piece.centerX, y: piece.centerY), scale: piece.scale, rotation: piece.rotation)
    }
}

/// A word or sticker drawn over a picture as the movie and the camera draw it, in a dashed frame with corner dots
/// while it's edited. One finger drags it; two turn and resize it (on the whole picture); a tap beside it lets it go.
/// What the finger shows is kept inside the picture and the sizes allowed, and is what's kept when it lifts.
struct PieceHandle: View {
    let piece: MoviePlan.Overlay
    /// The picture's frame, in points.
    let size: CGSize
    var isShown = true
    var isEditing = true
    /// A tap on the piece itself (a word: typed again).
    var tapped: (() -> Void)?
    let place: (PiecePlacement) -> Void
    let letGo: () -> Void
    @Environment(\.displayScale) private var displayScale
    @GestureState private var moved: CGSize = .zero
    @GestureState private var pinched = Pinch()

    struct Pinch: Equatable {
        var zoom: CGFloat = 1
        var turn: Angle = .zero
    }

    var body: some View {
        let placed = placement(moved: moved, pinch: pinched)
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: letGo)
            if isShown, let image = OverlayArt.image(piece, unit: min(size.width, size.height) / 402 * displayScale) {
                let side = CGSize(width: CGFloat(image.width) / displayScale, height: CGFloat(image.height) / displayScale)
                let zoom = placed.scale / piece.scale
                Image(decorative: image, scale: displayScale)
                    .overlay { if isEditing { frame(zoom: zoom) } }
                    .frame(width: side.width, height: side.height)
                    .scaleEffect(zoom)
                    .rotationEffect(.degrees(placed.rotation))
                    .onTapGesture { tapped?() }
                    .gesture(drag, including: isEditing ? .all : .none)
                    .position(x: placed.center.x * size.width, y: placed.center.y * size.height)
                    .accessibilityElement()
                    .accessibilityLabel(label)
                    .accessibilityAction(named: Text("Make bigger", bundle: .module, comment: "VoiceOver action on a word or sticker over a picture")) {
                        commit(PiecePlacement(center: placed.center, scale: placed.scale * 1.25, rotation: placed.rotation))
                    }
                    .accessibilityAction(named: Text("Make smaller", bundle: .module, comment: "VoiceOver action on a word or sticker over a picture")) {
                        commit(PiecePlacement(center: placed.center, scale: placed.scale / 1.25, rotation: placed.rotation))
                    }
                    .accessibilityAction(named: Text("Turn right", bundle: .module, comment: "VoiceOver action: turns a word or sticker clockwise")) {
                        commit(PiecePlacement(center: placed.center, scale: placed.scale, rotation: placed.rotation + 15))
                    }
                    .accessibilityAction(named: Text("Turn left", bundle: .module, comment: "VoiceOver action: turns a word or sticker anticlockwise")) {
                        commit(PiecePlacement(center: placed.center, scale: placed.scale, rotation: placed.rotation - 15))
                    }
                    .accessibilityIdentifier("piece.handle")
            }
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(.named(Self.space))
        .clipped()
        // Only while the piece is there to see.
        .simultaneousGesture(pinch, including: isShown && isEditing ? .all : .subviews)
    }

    private func placement(moved: CGSize, pinch: Pinch) -> PiecePlacement {
        PiecePlacement(
            center: CGPoint(x: piece.centerX + moved.width / max(size.width, 1), y: piece.centerY + moved.height / max(size.height, 1)),
            scale: piece.scale * Double(pinch.zoom),
            rotation: piece.rotation + pinch.turn.degrees
        )
    }

    /// Kept only when it changed: a drag against an edge makes no Undo step.
    private func commit(_ placement: PiecePlacement) {
        if placement != PiecePlacement(piece) { place(placement) }
    }

    private var label: Text {
        switch piece.kind {
        case .text: Text(verbatim: piece.text)
        default: piece.sticker?.title ?? Text("Sticker", bundle: .module, comment: "TX01: VoiceOver name of a sticker over the movie")
        }
    }

    private func frame(zoom: CGFloat) -> some View {
        let dot = Circle().fill(Color.white).frame(width: 10 / zoom, height: 10 / zoom)
        return Rectangle()
            .stroke(Color.white, style: StrokeStyle(lineWidth: 1.5 / zoom, dash: [6 / zoom, 4 / zoom]))
            .overlay(alignment: .topLeading) { dot.offset(x: -5 / zoom, y: -5 / zoom) }
            .overlay(alignment: .topTrailing) { dot.offset(x: 5 / zoom, y: -5 / zoom) }
            .overlay(alignment: .bottomLeading) { dot.offset(x: -5 / zoom, y: 5 / zoom) }
            .overlay(alignment: .bottomTrailing) { dot.offset(x: 5 / zoom, y: 5 / zoom) }
            .padding(-4 / zoom)
            .allowsHitTesting(false)
    }

    private static let space = "pieceStage"

    private var drag: some Gesture {
        // On the picture, not the turned piece: the finger's way is the piece's way.
        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
            .updating($moved) { value, moved, _ in moved = value.translation }
            .onEnded { commit(placement(moved: $0.translation, pinch: Pinch())) }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .simultaneously(with: RotateGesture())
            .updating($pinched) { value, pinch, _ in
                pinch = Pinch(zoom: value.first?.magnification ?? 1, turn: value.second?.rotation ?? .zero)
            }
            .onEnded { value in
                commit(placement(moved: .zero, pinch: Pinch(zoom: value.first?.magnification ?? 1, turn: value.second?.rotation ?? .zero)))
            }
    }
}

// MARK: - Add over the picture (TX02)

struct AddOverSheet: View {
    let model: MovieEditorModel
    /// A word: the typing screen opens next.
    let word: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Add over the picture", bundle: .module, comment: "TX02: the sheet's title")
                    .textStyle(TextStyle(.heading, size: 24, weight: 700, relativeTo: .title2))
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 24)
                Button(action: word) {
                    HStack(spacing: 14) {
                        Text(verbatim: "Aa")
                            .textStyle(TextStyle(.heading, size: 22, weight: 700, relativeTo: .title3))
                            .foregroundStyle(ColorToken.textLink.color)
                        Text("Text · a word or two", bundle: .module, comment: "TX02: adds a word over the movie")
                            .textStyle(TextStyle(.body, size: 16, weight: 700, relativeTo: .body))
                            .foregroundStyle(ColorToken.textPrimary.color)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 20)
                    .frame(minHeight: 56)
                    .background(HandCutCard(cornerRadius: 14).fill(ColorToken.surfaceChip.color))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 16)
                .accessibilityIdentifier("addOver.text")
                group(Text("Stickers", bundle: .module, comment: "TX02: the stickers' heading"))
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                    ForEach(OverlaySticker.allCases, id: \.self) { sticker in
                        Button { add(.sticker, sticker: sticker) } label: {
                            Group {
                                if let image = OverlayArt.sticker(sticker, side: 40 * displayScale) {
                                    Image(decorative: image, scale: displayScale)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 62)
                            .background(HandCutCard(cornerRadius: 14).fill(ColorToken.surfaceChip.color))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(sticker.title)
                        .accessibilityIdentifier("addOver.\(sticker)")
                    }
                }
                group(Text("Effects", bundle: .module, comment: "TX02: the confetti and fireworks heading"))
                HStack(spacing: 12) {
                    effect(.confetti, title: Text("Confetti", bundle: .module), sky: Color(hex: 0x2A1B21))
                    effect(.fireworks, title: Text("Fireworks", bundle: .module), sky: Color(hex: 0x1E2448))
                }
                // FX03: three more, smaller.
                HStack(spacing: 10) {
                    effect(.sparklers, title: OverlayKind.sparklers.effectName, sky: Color(hex: 0x2A1B21), height: 56)
                    effect(.snow, title: OverlayKind.snow.effectName, sky: Color(hex: 0x3A4C63), height: 56)
                    effect(.hearts, title: OverlayKind.hearts.effectName, sky: Color(hex: 0xF6D3DC), height: 56)
                }
                .padding(.top, 10)
                Text("Each lands at the playhead for 3 seconds; drag its ends on the Effects lane to change that.", bundle: .module)
                    .textStyle(TextStyle(.body, size: 13, weight: 500, relativeTo: .footnote))
                    .foregroundStyle(ColorToken.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14)
                    .padding(.bottom, 24)
            }
            .padding(.horizontal, 20)
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(ColorToken.surfaceSheet.color)
        .presentationDragIndicator(.visible)
    }

    private func group(_ title: Text) -> some View {
        title
            .textStyle(TextStyle(.body, size: 12, weight: 800, relativeTo: .caption1))
            .textCase(.uppercase)
            .foregroundStyle(ColorToken.textSecondary.color)
            .padding(.top, 20)
            .padding(.bottom, 8)
    }

    private func effect(_ kind: OverlayKind, title: Text, sky: Color, height: CGFloat = 76) -> some View {
        Button { add(kind) } label: {
            ZStack(alignment: .bottomLeading) {
                sky
                Canvas { context, size in
                    guard let image = OverlayArt.particles(kind, time: OverlayArt.previewTime(kind), length: 3, size: size, seed: 7) else { return }
                    context.draw(Image(decorative: image, scale: 1), in: CGRect(origin: .zero, size: size))
                }
                title
                    .textStyle(TextStyle(.body, size: 15, weight: 800, relativeTo: .subheadline))
                    .foregroundStyle(kind == .hearts ? ColorToken.textPrimary.color : ColorToken.mediaFrame.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(12)
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .clipShape(HandCutCard(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("addOver.\(kind)")
    }

    private func add(_ kind: OverlayKind, sticker: OverlaySticker? = nil) {
        model.addOverlay(kind, sticker: sticker)
        dismiss()
    }
}

extension OverlaySticker {
    var title: Text {
        switch self {
        case .heart: Text("Heart", bundle: .module)
        case .star: Text("Star", bundle: .module)
        case .sun: Text("Sun", bundle: .module)
        case .smile: Text("Smile", bundle: .module)
        case .flower: Text("Flower", bundle: .module)
        case .partyHat: Text("Party hat", bundle: .module)
        case .balloon: Text("Balloon", bundle: .module)
        case .sparkle: Text("Sparkle", bundle: .module)
        }
    }
}

// MARK: - Typing the word (TX03)

/// The word big on the dark, the keyboard up; its face, colour and outline or plate. Done keeps it (one Undo step),
/// Cancel leaves everything as it was.
struct WordSheet: View {
    /// A word as typed and styled.
    struct Word: Equatable {
        var text = ""
        var font = OverlayFont.bold
        var color = OverlayColor.sun
        var backing = OverlayBacking.outline
    }

    /// The word being changed; a new one starts empty.
    var initial = Word()
    let done: (Word) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var font: OverlayFont = .bold
    @State private var color: OverlayColor = .sun
    @State private var backing: OverlayBacking = .outline
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: { Text("Cancel", bundle: .module) }
                    .accessibilityIdentifier("word.cancel")
                Spacer()
                Button {
                    done(Word(text: text, font: font, color: color, backing: backing))
                    dismiss()
                } label: {
                    Text("Done", bundle: .module).fontWeight(.bold)
                }
                .foregroundStyle(ColorToken.actionCoral.color)
                .accessibilityIdentifier("word.done")
            }
            .textStyle(TextStyle(.body, size: 17, weight: 600, relativeTo: .body))
            .foregroundStyle(ColorToken.mediaFrame.color)
            .buttonStyle(.plain)
            .frame(minHeight: Size.minimumTapTarget)
            .padding(.horizontal, 20)
            .padding(.top, 12)
            Spacer(minLength: 16)
            TextField(text: $text, axis: .vertical) {
                Text("A word or two", bundle: .module, comment: "TX03: the empty word's placeholder")
            }
            .font(Font(OverlayArt.font(font, size: 52, typefaces: .current)))
            .foregroundStyle(Color(uiColor: OverlayArt.color(color)))
            .tint(ColorToken.actionCoral.color)
            .multilineTextAlignment(.center)
            .lineLimit(1...3)
            .focused($typing)
            // A dark colour on the dark: a light card behind it, so the word can be read while typed.
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color(hex: 0xFBF3EA).opacity(OverlayArt.isLight(color) ? 0 : 0.85)))
            .padding(.horizontal, 20)
            .accessibilityIdentifier("word.field")
            Spacer(minLength: 16)
            HStack(spacing: 8) {
                ForEach(OverlayFont.allCases, id: \.self) { face in
                    chip(face.title, isOn: face == font, id: "word.font.\(face)") { font = face }
                        .font(Font(OverlayArt.font(face, size: 16, typefaces: .current)))
                }
            }
            .padding(.horizontal, 20)
            HStack(spacing: 0) {
                ForEach(OverlayColor.allCases, id: \.self) { swatch in
                    Button { color = swatch } label: {
                        Circle()
                            .fill(Color(uiColor: OverlayArt.color(swatch)))
                            .frame(width: 28, height: 28)
                            .overlay { Circle().stroke(Color.white.opacity(0.5), lineWidth: 1) }
                            .padding(3)
                            .overlay { if swatch == color { Circle().stroke(Color.white, lineWidth: 2) } }
                            .frame(maxWidth: .infinity, minHeight: Size.minimumTapTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(swatch.title)
                    .accessibilityAddTraits(swatch == color ? .isSelected : [])
                    .accessibilityIdentifier("word.color.\(swatch)")
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            HStack(spacing: 8) {
                chip(Text("Outline", bundle: .module, comment: "TX03: the word drawn with an outline"), isOn: backing == .outline, id: "word.outline") { backing = .outline }
                chip(Text("On a plate", bundle: .module, comment: "TX03: the word on a hand-cut plate of its colour"), isOn: backing == .plate, id: "word.plate") { backing = .plate }
            }
            .textStyle(TextStyle(.body, size: 15, weight: 700, relativeTo: .subheadline))
            .padding(.horizontal, 20)
            .padding(.top, 10)
            Text("A word or two. Turn and resize it on the picture after Done.", bundle: .module)
                .textStyle(TextStyle(.body, size: 13, weight: 500, relativeTo: .footnote))
                .foregroundStyle(ColorToken.mediaFrame.color.opacity(0.7))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 12)
        }
        .background(Color(hex: 0x1E1418).ignoresSafeArea())
        .presentationBackground(Color(hex: 0x1E1418))
        .environment(\.colorScheme, .dark)
        .onAppear {
            text = initial.text
            font = initial.font
            color = initial.color
            backing = initial.backing
            typing = true
        }
    }

    private func chip(_ title: Text, isOn: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            title
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                // TX03 is always dark: plum on cream when picked, cream on the dark otherwise.
                .foregroundStyle(isOn ? Color(hex: 0x4B2938) : Color(hex: 0xFBF3EA))
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(Capsule().fill(isOn ? Color(hex: 0xFBF3EA) : Color.white.opacity(0.1)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

extension OverlayFont {
    var title: Text {
        switch self {
        case .bold: Text("Bold", bundle: .module, comment: "TX03: the heading face")
        case .round: Text("Round", bundle: .module, comment: "TX03: the round body face")
        case .hand: Text("Hand", bundle: .module, comment: "TX03: the handwriting face")
        case .type: Text("Type", bundle: .module, comment: "TX03: the typewriter face")
        }
    }
}

extension OverlayColor {
    var title: Text {
        switch self {
        case .cream: Text("Cream", bundle: .module)
        case .plum: Text("Plum", bundle: .module)
        case .coral: Text("Coral", bundle: .module)
        case .sun: Text("Yellow", bundle: .module)
        case .mint: Text("Mint", bundle: .module)
        case .sky: Text("Blue", bundle: .module)
        case .lilac: Text("Lilac", bundle: .module)
        case .ink: Text("Black", bundle: .module)
        }
    }
}
