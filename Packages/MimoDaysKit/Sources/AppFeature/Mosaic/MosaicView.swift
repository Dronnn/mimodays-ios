@preconcurrency import AVFoundation
import Core
import DesignSystem
import SwiftData
import SwiftUI

/// N28: Memories' timeline as the Mosaic (U13-U16), month by month in Memories' order; favorites and videos take the
/// larger pieces, and over each block its days ("2, 4 February"). A piece opens its Memory Card, or is ticked while
/// selecting (M13). A list of month chapters for Memories' lazy stack, each one the scroll anchor of its month.
struct MosaicMonths: View {
    /// Its own tiles source: the main picture and the selfie apart (U13).
    let model: MemoriesModel
    let width: CGFloat
    @Binding var selection: Set<UUID>?
    /// U16: pieces drift and videos loop where Memories' Motion is on and nothing covers the tab.
    var isLive = false
    @Environment(\.mosaicZoom) private var zoom
    /// The language's own direction, for the labels inside the left-to-right mosaic.
    @Environment(\.layoutDirection) private var direction
    /// Above each block, room for one line of its days at any text size.
    @ScaledMetric(relativeTo: .caption) private var labelHeight: CGFloat = 24

    /// A month: yyyymm and its moments, in Memories' order.
    struct Month: Identifiable, Equatable {
        let id: Int
        let items: [MemoryItem]
    }

    var body: some View {
        ForEach(Array(months.enumerated()), id: \.element.id) { index, month in
            // The month's name, then each block of days as a row of the lazy list: pieces are made as they come near
            // the screen, not a whole month at once; each piece redraws on its own; a month's layout is worked out
            // once (B4).
            MosaicChapterHeader(name: Self.monthName(month.id, now: model.now), doodle: Self.doodles[index % Self.doodles.count])
                .padding(.top, index == 0 ? 22 : 19)
                .padding(.bottom, 2)
                .id(month.id)
            let items = Dictionary(uniqueKeysWithValues: month.items.map { ($0.id, $0) })
            let rows = Self.blockRows(month, width: width, labelHeight: labelHeight)
            ForEach(rows, id: \.index) { row in
                MosaicBlockRow(
                    model: model, row: row, items: items, width: width, selection: $selection, isLive: isLive, zoom: zoom, direction: direction
                )
                // yyyymm and the block: the month at the top reads back as yyyymm.
                .modifier(RowPlace(id: month.id * ScrollProgress.blocksPerMonth + row.index, blocks: rows.count))
                .id(month.id * ScrollProgress.blocksPerMonth + row.index)
            }
        }
    }

    /// Month rows with their moments.
    var months: [Month] { Self.months(model.rows) }

    static func months(_ rows: [MemoryRow]) -> [Month] {
        var months: [Month] = []
        for row in rows {
            switch row {
            case let .month(key, _): months.append(Month(id: key, items: []))
            case let .day(_, items):
                guard let last = months.popLast() else { continue }
                months.append(Month(id: last.id, items: last.items + items))
            }
        }
        return months
    }

    /// "November", or "November 2025" from another year.
    static func monthName(_ key: Int, now: Date) -> String {
        let year = key / 100
        var components = DateComponents(year: year, month: key % 100, day: 1)
        components.calendar = Calendar.current
        guard let date = components.date else { return "" }
        let thisYear = Calendar.current.component(.year, from: now) == year
        return date.formatted(thisYear ? .dateTime.month(.wide) : .dateTime.month(.wide).year().locale(AppLanguage.shared.locale))
    }

    /// N28: a block's days in one month, earliest first: "4 February", "2, 4 February", "February 2, 4", "2., 4. Februar",
    /// "2月2、4日". The month's own date format, with every day's number where the day goes.
    static func days(_ keys: [Int], locale: Locale = AppLanguage.shared.locale) -> String {
        let keys = Array(Set(keys)).sorted()
        guard let last = keys.last else { return "" }
        let format = Date.FormatStyle(locale: locale, timeZone: .gmt).day().month(.wide).attributedStyle
        func written(_ key: Int) -> (text: AttributedString, day: Range<AttributedString.Index>?) {
            let text = MemoriesView.dayDate(key).formatted(format)
            return (text, text.runs[\.dateField].first { $0.0 == .day }?.1)
        }
        var (text, day) = written(last)
        guard keys.count > 1, let day else { return String(text.characters) }
        // German writes "4." for the day: each earlier day gets its dot too.
        let suffix = text[day.upperBound...].characters.first == "." ? "." : ""
        let separator = switch locale.language.languageCode?.identifier {
        case "ja", "zh": "、"
        case "ar": "، "
        default: ", "
        }
        let earlier = keys.dropLast().compactMap { key in
            let (other, range) = written(key)
            return range.map { String(other[$0].characters) + suffix }
        }
        text.replaceSubrange(day, with: AttributedString((earlier + [String(text[day].characters)]).joined(separator: separator)))
        return String(text.characters)
    }

    /// A block as one row of the list: its label, where it has one, and its pieces moved up so the row starts at 0.
    struct BlockRow {
        let index: Int
        let label: CGRect?
        let tiles: [MosaicLayout.Tile]
        let height: CGFloat
    }

    private struct LayoutKey: Hashable {
        let moments: [MosaicLayout.Moment]
        let width: CGFloat
        let labelHeight: CGFloat
    }

    /// Months' rows already worked out: a month is laid out again only when its moments or the width change.
    @MainActor private static var rowCache: [LayoutKey: [BlockRow]] = [:]

    @MainActor
    static func blockRows(_ month: Month, width: CGFloat, labelHeight: CGFloat) -> [BlockRow] {
        let key = LayoutKey(
            moments: month.items.map { MosaicLayout.Moment(id: $0.id, prefersLarge: $0.isFavorite || $0.mediaType == .video, day: $0.localDay) },
            width: width, labelHeight: labelHeight
        )
        if let rows = rowCache[key] { return rows }
        let rows = blockRows(MosaicLayout.chapter(key.moments, width: width, labelHeight: labelHeight), lanes: MosaicLayout.lanes(width: width))
        if rowCache.count > 600 { rowCache.removeAll() }
        rowCache[key] = rows
        return rows
    }

    /// Each block of pieces as a row, its label on top where it brings a new day: a busy day is many rows, made as they
    /// come near the screen (P15.7). Lanes side by side (iPad) interleave, so there the month stays one row.
    static func blockRows(_ layout: MosaicLayout.Chapter, lanes: Int) -> [BlockRow] {
        let labels = layout.blocks.map(\.label)
        guard lanes == 1, !layout.starts.isEmpty else {
            return [BlockRow(index: 0, label: labels.first, tiles: layout.tiles, height: layout.height)]
        }
        // One lane: the blocks, their tiles and their labels all go down in the same order.
        var rows: [BlockRow] = []
        var tile = 0
        for (index, top) in layout.starts.enumerated() {
            let bottom = index + 1 < layout.starts.count ? layout.starts[index + 1] : layout.height
            var tiles: [MosaicLayout.Tile] = []
            while tile < layout.tiles.count, layout.tiles[tile].frame.minY < bottom || index + 1 == layout.starts.count {
                let next = layout.tiles[tile]
                tiles.append(MosaicLayout.Tile(id: next.id, frame: next.frame.offsetBy(dx: 0, dy: -top), tilt: next.tilt))
                tile += 1
            }
            let label = labels.first { $0.minY == top }
            rows.append(BlockRow(index: index, label: label?.offsetBy(dx: 0, dy: -top), tiles: tiles, height: bottom - top))
        }
        return rows
    }

    /// U13: a hand-drawn mark by each month, in turn: the apricot star near the trailing edge, then the ticks just
    /// after the name.
    private static let doodles: [Doodle] = [
        Doodle(icon: .markStarSolo, size: CGSize(width: 39.2, height: 40.4), alignment: .topTrailing, offset: CGSize(width: -19, height: -12)),
        Doodle(icon: .markTicksA, size: CGSize(width: 26.7, height: 22.5), alignment: .topLeading, offset: CGSize(width: 220, height: -10)),
    ]

    struct Doodle {
        let icon: Icon
        let size: CGSize
        let alignment: Alignment
        let offset: CGSize
    }
}

/// N28: a month's name with its brush underline and doodle.
private struct MosaicChapterHeader: View {
    let name: String
    let doodle: MosaicMonths.Doodle

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name)
                .textStyle(.mosaicChapter)
                .foregroundStyle(ColorToken.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            Icon.markBrush.image
                .resizable()
                .frame(width: 196.3, height: 12.9)
                .foregroundStyle(ColorToken.actionCoral.color)
                .padding(.leading, -2)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 26)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: doodle.alignment) {
            doodle.icon.image
                .resizable()
                .frame(width: doodle.size.width, height: doodle.size.height)
                .foregroundStyle(ColorToken.accentApricot.color)
                .offset(doodle.offset)
                .accessibilityHidden(true)
        }
    }
}

/// N28: one block of a month's days, its label over its pieces, in the block's own space.
private struct MosaicBlockRow: View {
    let model: MemoriesModel
    let row: MosaicMonths.BlockRow
    let items: [UUID: MemoryItem]
    let width: CGFloat
    @Binding var selection: Set<UUID>?
    let isLive: Bool
    let zoom: Namespace.ID?
    let direction: LayoutDirection

    var body: some View {
        ZStack(alignment: .topLeading) {
            // The layout counts from the left edge; a mosaic reads the same either way, its labels in their language.
            if let label = row.label {
                Text(MosaicMonths.days(row.tiles.compactMap { items[$0.id]?.localDay }))
                    .textStyle(.labelCaps)
                    .foregroundStyle(ColorToken.textSecondary.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 6)
                    .frame(width: label.width, height: label.height, alignment: .bottomLeading)
                    .environment(\.layoutDirection, direction)
                    .offset(x: label.minX, y: label.minY)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(row.tiles, id: \.id) { tile in
                if let item = items[tile.id] {
                    MosaicTile(model: model, item: item, tile: tile, selection: $selection, isLive: isLive, zoom: zoom)
                }
            }
        }
        .frame(width: width, height: row.height, alignment: .topLeading)
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// One piece of the Mosaic: it reads its own details and pictures, so only it redraws when they come.
private struct MosaicTile: View {
    let model: MemoriesModel
    let item: MemoryItem
    let tile: MosaicLayout.Tile
    @Binding var selection: Set<UUID>?
    let isLive: Bool
    let zoom: Namespace.ID?

    var body: some View {
        Group {
            if selection != nil {
                SelectableTile(selection: $selection, id: item.id, shape: AnyShape(MemoryCardOutline())) {
                    face(isLive: false)
                }
            } else {
                MomentTileLink(MemoriesRoute.moment(MomentPager(ids: model.allIDs, start: item.id, origin: model.showsVault ? .vault : .mosaic))) {
                    face(isLive: isLive)
                        .modifier(ZoomSource(id: item.id, namespace: zoom))
                }
                .buttonStyle(.plain)
            }
        }
        .rotationEffect(.degrees(tile.tilt))
        .offset(x: tile.frame.minX, y: tile.frame.minY)
        .task { await model.load(item.id) }
        .accessibilityIdentifier("mosaic.piece")
    }

    private func face(isLive: Bool) -> some View {
        MosaicPiece(
            item: item, detail: model.details[item.id], image: model.images[item.id], selfie: model.selfies[item.id], isLive: isLive
        )
        .frame(width: tile.frame.width, height: tile.frame.height)
    }
}

/// `Mosaic / Photo`, `Mosaic / Video`: the main picture in a hand-cut frame (cream; plum in dark, U15) with a soft shadow, and the selfie in
/// a small tilted window inset from the top corner where the moment has one; a video's length on a loop chip, a heart
/// for a favorite.
struct MosaicPiece: View {
    let item: MemoryItem
    let detail: TileDetail?
    let image: UIImage?
    var selfie: UIImage?
    /// U16: photos drift (Ken Burns, 12 s), pictures move against the scroll, videos loop while on screen.
    var isLive = false
    @State private var isOnScreen = false
    @State private var drifts = false
    @Environment(\.locksOpen) private var locksOpen

    private var moves: Bool { isLive && isOnScreen && !isCovered }
    /// N27 PL07: locked, and the pattern not drawn yet.
    private var isCovered: Bool { item.isLocked && !locksOpen }

    var body: some View {
        if isCovered {
            LockedCover()
                .clipShape(MemoryCardOutline())
                .overlay { MemoryCardOutline().strokeBorder(ColorToken.mosaicFrame.color, lineWidth: 4) }
                .background { TileBacking() }
                .contentShape(MemoryCardOutline())
                .accessibilityAddTraits(.isButton)
        } else {
            piece
        }
    }

    private var piece: some View {
        Color(hex: 0xC9B8AA)
            .overlay {
                // II06: a written moment is paper with its first words.
                if item.mediaType == .text {
                    PaperTileFace(excerpt: detail?.excerpt, face: item.paperFace, glyphSize: 18)
                } else {
                    picture
                }
            }
            .clipShape(MemoryCardOutline())
            .overlay { MemoryCardOutline().strokeBorder(ColorToken.mosaicFrame.color, lineWidth: 4) }
            .background { TileBacking() }
            .overlay(alignment: .topTrailing) {
                if let selfie {
                    GeometryReader { proxy in
                        // U13: about 50 pt across on every piece, a little smaller on the narrowest.
                        let width = min(50, proxy.size.width * 0.36)
                        SelfieFrame { Image(uiImage: selfie).filling() }
                            .frame(width: width)
                            .padding(.top, 9)
                            .padding(.trailing, 11)
                            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topTrailing)
                    }
                    .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let duration = detail?.duration {
                    VideoBadge(duration: duration)
                        .padding(10)
                } else if detail?.isLivePhoto == true {
                    // N28: what the timeline's tiles showed, on the pieces that took their place.
                    LiveBadge().scaleEffect(0.85, anchor: .bottomLeading).padding(8)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 6) {
                    // A voice note alone already shows its own; any other moment with one gets the badge.
                    if detail?.hasVoiceNote == true, item.paperFace != .voice { VoiceBadge() }
                    if item.isFavorite {
                        HeartShape()
                            .fill(ColorToken.actionCoral.color)
                            .frame(width: 16, height: 14)
                    }
                }
                .padding(item.isFavorite ? 12 : 8)
            }
            .contentShape(MemoryCardOutline())
            // B2 (Andrew, 2026-12-05): held, the piece itself lifts - its own size, outline and window, its video
            // playing in it - not a larger picture on a white plate. Held here, not on the drifting picture, so it
            // grows from the piece as it is.
            .tileMotion(item.id, isVideo: false, still: nil, plays: false)
            .onScrollVisibilityChange(threshold: 0.3) { visible in
                isOnScreen = visible
            }
            .onChange(of: moves && item.mediaType == .photo, initial: true) { _, on in drifts = on }
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
    }

    /// A little larger than the piece, so the drift and the parallax never show its edge.
    private var picture: some View {
        ZStack {
            // Takes touches, which the filled picture doesn't: holding a video plays it.
            Color.clear.contentShape(Rectangle())
            if let image {
                if isLive, item.mediaType == .photo {
                    DriftingPicture(image: image, drifts: drifts, anchor: driftAnchor)
                } else {
                    Image(uiImage: image).filling()
                }
            }
        }
        // H.9: the main stream plays; the selfie is drawn over the piece, a still.
        .tileMotion(item.id, isVideo: item.mediaType == .video, still: nil, holds: false)
        .scaleEffect(isLive ? 1.06 : 1, anchor: driftAnchor)
        .modifier(MosaicParallax(isOn: isLive))
    }

    /// Each photo drifts towards its own corner, from its id.
    private var driftAnchor: UnitPoint {
        [.topLeading, .topTrailing, .bottomLeading, .bottomTrailing, .center][Int(item.id.uuid.0) % 5]
    }

    private var label: Text {
        let time = Text(item.captured.instant, format: .dateTime.month(.wide).day().hour().minute())
        let kind = detail?.isLivePhoto == true ? Text("Live Photo", bundle: .module) : MemoryTile.kind(item.mediaType, face: item.paperFace)
        var text = item.isFavorite
            ? Text("\(kind) from \(time), favorite", bundle: .module)
            : Text("\(kind) from \(time)", bundle: .module)
        // N28: as much as the timeline's tiles read.
        if let excerpt = detail?.excerpt { text = text + Text(verbatim: ", ") + Text(excerpt) }
        if item.origin == .randomPrompt { text = text + Text(verbatim: ", ") + Text("surprise", bundle: .module) }
        if detail?.hasVoiceNote == true { text = text + Text(verbatim: ", ") + Text("Description has voice note", bundle: .module) }
        return text
    }
}

/// The piece a Memory Card grows out of (U40), where there is a namespace for it.
private struct ZoomSource: ViewModifier {
    let id: UUID
    let namespace: Namespace.ID?

    func body(content: Content) -> some View {
        if let namespace {
            content.matchedTransitionSource(id: id, in: namespace) { $0.clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)) } // the only clip iOS takes here
        } else {
            content
        }
    }
}


/// U16's drift (Ken Burns), run by Core Animation: twelve seconds in towards the photo's corner and back, without the
/// main thread. As a SwiftUI animation every drifting photo was worked out again on every frame (B4).
private struct DriftingPicture: UIViewRepresentable {
    let image: UIImage
    let drifts: Bool
    let anchor: UnitPoint

    final class Picture: UIView {
        let imageView = UIImageView()
        var anchor = CGPoint(x: 0.5, y: 0.5) {
            didSet { setNeedsLayout() }
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            addSubview(imageView)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            imageView.layer.anchorPoint = anchor
            imageView.bounds = CGRect(origin: .zero, size: bounds.size)
            imageView.center = CGPoint(x: bounds.width * anchor.x, y: bounds.height * anchor.y)
        }

        func drift(_ on: Bool) {
            let key = "drift"
            if on, imageView.layer.animation(forKey: key) == nil {
                // From the still's own 1.06 to 1.14, as the drift always went.
                let animation = CABasicAnimation(keyPath: "transform.scale")
                animation.fromValue = 1
                animation.toValue = 1.14 / 1.06
                animation.duration = 12
                animation.autoreverses = true
                animation.repeatCount = .infinity
                animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                animation.isRemovedOnCompletion = false
                imageView.layer.add(animation, forKey: key)
            } else if !on {
                imageView.layer.removeAnimation(forKey: key)
            }
        }
    }

    func makeUIView(context: Context) -> Picture {
        Picture()
    }

    func updateUIView(_ picture: Picture, context: Context) {
        if picture.imageView.image !== image { picture.imageView.image = image }
        let point = CGPoint(x: anchor.x, y: anchor.y)
        if picture.anchor != point { picture.anchor = point }
        picture.drift(drifts)
    }
}

/// Reports a block row's place in the visible area to Memories' date tab, while the row is laid out.
private struct RowPlace: ViewModifier {
    let id: Int
    let blocks: Int
    @Environment(\.monthProgress) private var progress

    func body(content: Content) -> some View {
        if let progress {
            content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { progress.row(id, blocks: blocks, at: $0) }
                .onDisappear { progress.row(id, blocks: blocks, at: nil) }
        } else {
            content
        }
    }
}

/// A piece's frame colour and soft shadow as one picture, drawn once per size: a live shadow on every turned piece
/// costs the scroll an offscreen pass each frame (B4).
struct TileBacking: View {
    @Environment(\.self) private var environment
    @Environment(\.displayScale) private var displayScale

    /// Room for the shadow around the piece: its blur and its drop.
    private static let margin: CGFloat = 12

    var body: some View {
        GeometryReader { proxy in
            if let image = image(proxy.size) {
                Image(uiImage: image)
                    .frame(width: proxy.size.width + Self.margin * 2, height: proxy.size.height + Self.margin * 2)
                    .offset(x: -Self.margin, y: -Self.margin)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct Key: Hashable {
        let width: Int, height: Int
        let fill: Color.Resolved, shadow: Color.Resolved
        let scale: CGFloat
    }

    @MainActor private static var images: [Key: UIImage] = [:]

    private func image(_ size: CGSize) -> UIImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let fill = ColorToken.mosaicFrame.color.resolve(in: environment)
        let shadow = ColorToken.textPrimary.color.opacity(0.14).resolve(in: environment)
        let key = Key(width: Int((size.width * 2).rounded()), height: Int((size.height * 2).rounded()), fill: fill, shadow: shadow, scale: displayScale)
        if let image = Self.images[key] { return image }
        let margin = Self.margin
        let format = UIGraphicsImageRendererFormat()
        format.scale = displayScale
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: size.width + margin * 2, height: size.height + margin * 2), format: format).image { context in
            let cg = context.cgContext
            // As SwiftUI's radius 4: a blur of twice that.
            cg.setShadow(offset: CGSize(width: 0, height: 3), blur: 8, color: shadow.cgColor)
            cg.setFillColor(fill.cgColor)
            cg.addPath(MemoryCardOutline().path(in: CGRect(x: margin, y: margin, width: size.width, height: size.height)).cgPath)
            cg.fillPath()
        }
        if Self.images.count > 200 { Self.images.removeAll() }
        Self.images[key] = image
        return image
    }
}
