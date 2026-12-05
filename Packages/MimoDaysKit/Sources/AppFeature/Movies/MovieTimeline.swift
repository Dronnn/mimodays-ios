import DesignSystem
import Persistence
import SwiftUI

/// U50 `Editor / Lanes`: the picture lane (clips and text cards in play order, a dot between two items for their
/// transition), each clip's own sound, the voice comments and the music, scrolled together under one playhead.
/// Items are as wide as they play long. Tap to choose, long-press and drag to move, tap a dot to change it.
struct MovieTimeline: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    let model: MovieEditorModel
    /// A transition dot: the item it leads into.
    let transition: (Int) -> Void
    /// Each music piece's and voice-over's length, once read, by file: its band runs from where it starts for as
    /// long as it lasts.
    @State private var lengths: [String: Double] = [:]
    /// A piece being dragged along its lane: where it started and the start it has now.
    @State private var dragging: (id: UUID, from: Double)?
    @State private var isScrubbing = false

    /// Points per second of movie, and the narrowest an item gets.
    static let pointsPerSecond: CGFloat = 12
    static let narrowest: CGFloat = 52
    static let spacing: CGFloat = 4
    static let laneHeight: CGFloat = 48
    static let gutter: CGFloat = 44
    /// Picture, the clips' own sound, voice comments, voice-overs, music (N29).
    static let lanes: CGFloat = 5
    private static let lanesSpace = "movieLanes"

    var body: some View {
        let widths = model.plan.clips.map { Self.width($0.duration) }
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                laneIcon(.glyphPhotos, Text("Picture", bundle: .module))
                laneIcon(.glyphSpeaker, Text("Original sound", bundle: .module))
                laneIcon(.glyphNote, Text("Voice comments", bundle: .module))
                laneIcon(.glyphMic, Text("Your voice", bundle: .module))
                laneIcon(.glyphMusic, Text("Music", bundle: .module))
            }
            .frame(width: Self.gutter)
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    VStack(alignment: .leading, spacing: 0) {
                        pictureLane(widths)
                        soundLane(widths)
                        voiceLane(widths)
                        pieceLane(.voiceover, widths)
                        pieceLane(.soundtrack, widths)
                    }
                    .overlay(alignment: .topLeading) { playhead(widths) }
                    .coordinateSpace(.named(Self.lanesSpace))
                    .padding(.trailing, 16)
                }
                .scrollIndicators(.hidden)
                .onChange(of: model.selected) { _, index in
                    withAnimation(reduceMotion ? nil : .snappy) { reader.scrollTo(index, anchor: .center) }
                }
            }
        }
        .frame(height: Self.laneHeight * Self.lanes)
        .task(id: model.tracks.map(\.relativePath)) {
            for track in model.tracks where lengths[track.relativePath] == nil {
                lengths[track.relativePath] = await model.length(of: track)
            }
        }
        // Time runs left to right in every language, as on the preview's scrubber: the playhead's offset, the lanes
        // and a touch agree (rev-library).
        .environment(\.layoutDirection, .leftToRight)
    }

    static func width(_ duration: Double) -> CGFloat {
        max(CGFloat(duration) * pointsPerSecond, narrowest)
    }

    private func laneIcon(_ icon: Icon, _ label: Text) -> some View {
        icon.image
            .resizable()
            .frame(width: 22, height: 22)
            .foregroundStyle(ColorToken.textPrimary.color)
            .frame(width: Self.gutter, height: Self.laneHeight)
            .overlay(alignment: .bottom) { separator }
            .accessibilityElement()
            .accessibilityLabel(label)
    }

    private var separator: some View {
        Color(hex: 0x4B2938).opacity(0.1).frame(height: 1)
    }

    private func lane(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: Self.spacing) { content() }
            .frame(height: Self.laneHeight)
            .overlay(alignment: .bottom) { separator.padding(.leading, -Self.gutter) }
    }

    // MARK: Picture

    private func pictureLane(_ widths: [CGFloat]) -> some View {
        lane {
            ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                tile(item, index: index, width: widths.indices.contains(index) ? widths[index] : Self.narrowest)
                    .id(index)
                    .overlay(alignment: .leading) {
                        if index > 0 { dot(index).offset(x: -Self.spacing / 2 - 10) }
                    }
                    .zIndex(index == model.selected ? 1 : 0)
            }
        }
    }

    private func tile(_ item: MovieEditorModel.Item, index: Int, width: CGFloat) -> some View {
        let isSelected = index == model.selected
        let shape = Self.blob(index)
        return Group {
            switch item {
            case let .clip(clip): clipFace(clip)
            case let .card(card): cardFace(card)
            }
        }
        .frame(width: width, height: 40)
        .clipShape(shape)
        .overlay { if isSelected { shape.stroke(ColorToken.actionCoral.color, lineWidth: 3) } }
        .contentShape(Rectangle())
        .onTapGesture { model.select(index) }
        .draggable(String(index)) {
            Group {
                switch item {
                case let .clip(clip): clipFace(clip)
                case let .card(card): cardFace(card)
                }
            }
            .frame(width: width, height: 40)
            .clipShape(shape)
        }
        .dropDestination(for: String.self) { items, _ in
            guard let source = items.first.flatMap(Int.init) else { return false }
            model.move(from: source, to: index)
            return true
        }
        .accessibilityElement()
        .accessibilityLabel(label(item, index: index))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.select(index) }
        .accessibilityAction(named: Text("Move earlier", bundle: .module)) { model.move(from: index, to: index - 1) }
        .accessibilityAction(named: Text("Move later", bundle: .module)) { model.move(from: index, to: index + 1) }
        .accessibilityIdentifier(item.card == nil ? "editor.clip" : "editor.card")
    }

    private static func blob(_ index: Int) -> AnyShape {
        switch index % 3 {
        case 0: AnyShape(StripBlobA())
        case 1: AnyShape(StripBlobB())
        default: AnyShape(StripBlobC())
        }
    }

    /// rev-library: the picture is read when the clip scrolls into view, and again if the cache let it go meanwhile;
    /// clips far along a long timeline don't all load at once.
    private func clipFace(_ clip: MovieClip) -> some View {
        let id = clip.moment?.id
        return Color(hex: 0xC9B8AA)
            .overlay {
                // A written moment: its paper, as on every other tile.
                if clip.moment?.mediaType == .text {
                    PaperTileFace(face: clip.moment?.paperFace, glyphSize: 12)
                } else if let id, let image = model.tiles.images[id] {
                    Image(uiImage: image).filling()
                }
            }
            .onScrollVisibilityChange(threshold: 0.01) { visible in
                guard visible, let id else { return }
                Task { await model.tiles.load(id) }
            }
    }

    /// `Editor / Text card` on the lane: "Aa" in coral and the words, on paper or plum.
    private func cardFace(_ card: MovieTextCard) -> some View {
        let dark = card.look != .paper
        return VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "Aa")
                .textStyle(TextStyle(.body, size: 11, weight: 800, relativeTo: .caption2, maximumScale: 1))
                .foregroundStyle(ColorToken.actionCoral.color)
            Text(card.text)
                .textStyle(TextStyle(.body, size: 12, weight: 700, relativeTo: .caption2, maximumScale: 1))
                .foregroundStyle(dark ? ColorToken.mediaFrame.color : ColorToken.textPrimary.color)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(dark ? Color(hex: 0x4B2938) : ColorToken.surfaceCard.color)
    }

    /// The transition into item `index`: a coral wave for Atmosphere, a slash for a fade, a small dot for a cut.
    private func dot(_ index: Int) -> some View {
        let transition = model.transition(at: index)
        return Button { self.transition(index) } label: {
            ZStack {
                switch transition {
                case .cut:
                    Circle().fill(ColorToken.surfaceChip.color).overlay(Circle().strokeBorder(ColorToken.textSecondary.color, lineWidth: 1)).frame(width: 10, height: 10)
                case .fade:
                    Circle().fill(ColorToken.textSecondary.color).frame(width: 20, height: 20)
                        .overlay { Text(verbatim: "⁄").font(.system(size: 13, weight: .bold)).foregroundStyle(ColorToken.mediaFrame.color) }
                case .atmosphere:
                    Circle().fill(ColorToken.actionCoral.color).frame(width: 20, height: 20)
                        .overlay { Image(systemName: "water.waves").font(.system(size: 9, weight: .bold)).foregroundStyle(ColorToken.mediaFrame.color) }
                }
            }
            .frame(width: 20, height: Size.minimumTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Transition into item \(index + 1)", bundle: .module))
        .accessibilityValue(transition.title)
        .accessibilityIdentifier("editor.transition.\(index)")
    }

    // MARK: Sound

    /// Each video's own sound as bars, its level when it isn't full, a dashed outline when it's off.
    private func soundLane(_ widths: [CGFloat]) -> some View {
        lane {
            ForEach(Array(model.plan.clips.enumerated()), id: \.offset) { index, clip in
                let width = widths[index]
                Group {
                    if case let .video(_, _, hasAudio) = clip.media, hasAudio {
                        if clip.soundOn {
                            WaveBars(seed: clip.momentID.hashValue, color: ColorToken.textSecondary.color)
                                .overlay(alignment: .top) {
                                    if clip.volume < 0.995 {
                                        Text(clip.volume, format: .percent.precision(.fractionLength(0)))
                                            .textStyle(TextStyle(.body, size: 10, weight: 800, relativeTo: .caption2, maximumScale: 1))
                                            .foregroundStyle(ColorToken.textPrimary.color)
                                            .offset(y: -2)
                                    }
                                }
                        } else {
                            ReviewChipBlob()
                                .stroke(ColorToken.textSecondary.color, style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                                .overlay {
                                    Text("muted", bundle: .module, comment: "U50: a clip whose own sound is off")
                                        .textStyle(TextStyle(.body, size: 10, weight: 700, relativeTo: .caption2, maximumScale: 1))
                                        .foregroundStyle(ColorToken.textSecondary.color)
                                }
                                .padding(.vertical, 8)
                        }
                    } else {
                        Color.clear
                    }
                }
                .frame(width: width, height: 34)
                .accessibilityHidden(true)
            }
        }
    }

    // MARK: Voice

    /// Where voice comments play: coral shapes with bars, as long as they last within their item.
    private func voiceLane(_ widths: [CGFloat]) -> some View {
        lane {
            ForEach(Array(model.plan.clips.enumerated()), id: \.offset) { index, clip in
                let width = widths[index]
                let length = model.voiceLength(at: index).map { min(Self.width($0), width) }
                ZStack(alignment: .leading) {
                    Color.clear
                    if let length {
                        FieldBlob()
                            .fill(ColorToken.actionCoral.color)
                            .overlay { WaveBars(seed: index &* 31, color: ColorToken.mediaFrame.color).padding(.horizontal, 6) }
                            .frame(width: length, height: 30)
                    }
                }
                .frame(width: width)
                .accessibilityHidden(true)
            }
        }
    }

    // MARK: Voice-overs and music

    /// N29: every voice-over, or every music piece, on a sage band from where it plays for as long as it lasts, with
    /// its name and level, a song's fade in and out drawn. Pieces may overlap: each plays. Tap one to pick it (the
    /// Audio panel's level and Remove act on it); hold it a moment, then drag, to move it in time.
    private func pieceLane(_ kind: AudioTrackKind, _ widths: [CGFloat]) -> some View {
        let total = widths.reduce(0, +) + Self.spacing * CGFloat(max(widths.count - 1, 0))
        let bands = model.tracks.filter { $0.kind == kind }.map { piece in
            // A piece being dragged follows the finger; the others are where the movie plays them.
            let at = dragging?.id == piece.id ? piece.startOffset : model.plannedStart(of: piece)
            let start = x(at: at, widths)
            let end = lengths[piece.relativePath].map { x(at: at + $0, widths) } ?? total
            return (piece: piece, start: start, width: max(min(end, total) - start, 34))
        }
        // Overlapping pieces take a row each, so every one can be tapped and dragged.
        let rows = Self.rows(bands.map { ($0.start, $0.start + $0.width) })
        let count = CGFloat((rows.max() ?? 0) + 1)
        let height = count == 1 ? 34 : (Self.laneHeight - 4) / count - 2
        return lane {
            ZStack(alignment: .topLeading) {
                Color.clear.frame(width: total, height: count == 1 ? 34 : Self.laneHeight - 4)
                ForEach(Array(bands.enumerated()), id: \.element.piece.id) { index, band in
                    let piece = band.piece
                    let selected = model.track?.id == piece.id
                    RibbonBlob()
                        .fill(ColorToken.accentSage.color.opacity(selected ? 0.85 : 0.55))
                        .overlay { if kind == .soundtrack { MusicEnvelope().stroke(Color(hex: 0x4F6B4A), lineWidth: 1.5) } }
                        .overlay { if selected { RibbonBlob().stroke(ColorToken.actionCoral.color, lineWidth: 2) } }
                        .overlay(alignment: .leading) {
                            Text(verbatim: "\(piece.title) · \(piece.gain.formatted(.percent.precision(.fractionLength(0)).locale(locale)))")
                                .textStyle(TextStyle(.body, size: count > 2 ? 9 : 11, weight: 700, relativeTo: .caption2, maximumScale: 1))
                                .foregroundStyle(Color(hex: 0x3B4E37))
                                .lineLimit(1)
                                .padding(.leading, 12)
                        }
                        .frame(width: band.width, height: height)
                        .scaleEffect(dragging?.id == piece.id ? 1.04 : 1)
                        .contentShape(Rectangle())
                        .onTapGesture { model.selectTrack(piece.id) }
                        .gesture(move(piece, widths))
                        .offset(x: band.start, y: CGFloat(rows[index]) * (height + 2))
                        .accessibilityElement()
                        .accessibilityLabel(Text(verbatim: piece.title))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { model.selectTrack(piece.id) }
                }
            }
            .frame(width: total, alignment: .leading)
        }
    }

    /// Each band's row: the first one free where it starts.
    static func rows(_ bands: [(start: CGFloat, end: CGFloat)]) -> [Int] {
        var ends: [CGFloat] = []
        return bands.map { band in
            if let row = ends.firstIndex(where: { $0 <= band.start }) {
                ends[row] = band.end
                return row
            }
            ends.append(band.end)
            return ends.count - 1
        }
    }

    /// Held, then dragged: the piece follows the finger in time; one Undo step for the whole move.
    private func move(_ piece: MovieAudioTrack, _ widths: [CGFloat]) -> some Gesture {
        LongPressGesture(minimumDuration: 0.3)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.lanesSpace)))
            .onChanged { value in
                guard case let .second(true, drag) = value, let drag else { return }
                if dragging?.id != piece.id {
                    model.beginLevelChange()
                    model.selectTrack(piece.id)
                    dragging = (piece.id, piece.startOffset)
                }
                guard let from = dragging?.from else { return }
                model.moveTrack(piece.id, to: time(at: x(at: from, widths) + drag.translation.width, widths))
            }
            .onEnded { _ in
                guard dragging != nil else { return }
                dragging = nil
                model.endLevelChange()
            }
    }

    /// Where `seconds` into the movie is across the lanes.
    private func x(at seconds: Double, _ widths: [CGFloat]) -> CGFloat {
        guard let position = model.position(at: seconds), widths.indices.contains(position.index) else { return 0 }
        return widths.prefix(position.index).reduce(0, +) + Self.spacing * CGFloat(position.index) + widths[position.index] * position.fraction
    }

    // MARK: Playhead

    /// The coral line and knob at the movie's time, across every lane.
    private func playhead(_ widths: [CGFloat]) -> some View {
        let starts = model.starts
        var x: CGFloat = 0
        if let playhead = model.playhead, widths.indices.contains(playhead.index) {
            x = widths.prefix(playhead.index).reduce(0, +) + Self.spacing * CGFloat(playhead.index) + widths[playhead.index] * playhead.fraction
        } else if starts.isEmpty {
            x = 0
        }
        return ZStack(alignment: .top) {
            // A wide grip: the line itself is too thin to catch.
            Color.clear.frame(width: 36, height: Self.laneHeight * Self.lanes).contentShape(Rectangle())
            Capsule().fill(ColorToken.actionCoral.color).frame(width: 2, height: Self.laneHeight * Self.lanes)
            Circle().fill(ColorToken.actionCoral.color).frame(width: isScrubbing ? 16 : 11, height: isScrubbing ? 16 : 11)
                .offset(y: isScrubbing ? -7 : -5)
        }
        .frame(width: 36)
        .offset(x: x - 18)
        // Andrew, 2026-12-05: dragged left and right, the picture follows, as in video editors.
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.lanesSpace))
                .onChanged { drag in
                    if !isScrubbing {
                        isScrubbing = true
                        model.pause()
                    }
                    model.seek(to: time(at: drag.location.x, widths))
                }
                .onEnded { _ in
                    isScrubbing = false
                    model.selectAtPlayhead()
                }
        )
        .accessibilityHidden(true)
    }

    /// The movie's time under `x` on the lanes: each tile spans its item's length.
    private func time(at x: CGFloat, _ widths: [CGFloat]) -> Double {
        let clips = model.plan.clips
        var left: CGFloat = 0
        for (index, width) in widths.enumerated() where clips.indices.contains(index) {
            if x < left + width + Self.spacing || index == widths.count - 1 {
                let fraction = min(max(Double((x - left) / width), 0), 1)
                return model.starts[index] + fraction * clips[index].duration
            }
            left += width + Self.spacing
        }
        return 0
    }

    private func label(_ item: MovieEditorModel.Item, index: Int) -> Text {
        switch item {
        case .clip:
            let number = model.items.prefix(index + 1).count { $0.clip != nil }
            return Text("Clip \(number) of \(model.clipCount)", bundle: .module)
        case let .card(card):
            return Text("Text card: \(card.text)", bundle: .module)
        }
    }
}

/// Bars that read as sound, the same for the same seed.
private struct WaveBars: View {
    let seed: Int
    let color: Color

    var body: some View {
        Canvas { context, size in
            var generator = SplitMix(seed: UInt64(bitPattern: Int64(seed)))
            let step: CGFloat = 4
            var x: CGFloat = 1
            while x < size.width - 1 {
                let height = size.height * (0.25 + 0.7 * CGFloat(generator.next() % 1000) / 1000)
                let bar = CGRect(x: x, y: (size.height - height) / 2, width: 2, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 1), with: .color(color))
                x += step
            }
        }
    }
}

/// The music's level line: up over the first stretch, along, and down at the end.
private struct MusicEnvelope: Shape {
    func path(in rect: CGRect) -> Path {
        let fade = min(rect.width * 0.12, 40)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 4, y: rect.maxY - 4))
        path.addLine(to: CGPoint(x: rect.minX + fade, y: rect.minY + 6))
        path.addLine(to: CGPoint(x: rect.maxX - fade, y: rect.minY + 6))
        path.addLine(to: CGPoint(x: rect.maxX - 4, y: rect.maxY - 4))
        return path
    }
}

private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

extension MovieTransition {
    var title: Text {
        switch self {
        case .cut: Text("Cut", bundle: .module)
        case .fade: Text("Fade", bundle: .module)
        case .atmosphere: Text("Atmosphere", bundle: .module)
        }
    }
}
