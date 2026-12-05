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
            // Each month and each piece is its own view, so a picture coming in or a piece starting to play redraws
            // that piece alone, and a month's layout is worked out only when its moments change (B4).
            MosaicChapter(
                model: model, month: month, doodle: Self.doodles[index % Self.doodles.count], width: width, labelHeight: labelHeight,
                selection: $selection, isLive: isLive, zoom: zoom, direction: direction
            )
            .padding(.top, index == 0 ? 22 : 19)
            .id(month.id)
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

/// N28: one month of the Mosaic: its name, its blocks' days and its pieces.
private struct MosaicChapter: View {
    let model: MemoriesModel
    let month: MosaicMonths.Month
    let doodle: MosaicMonths.Doodle
    let width: CGFloat
    let labelHeight: CGFloat
    @Binding var selection: Set<UUID>?
    let isLive: Bool
    let zoom: Namespace.ID?
    let direction: LayoutDirection

    var body: some View {
        chapter(month, doodle: doodle)
    }

    private func chapter(_ month: MosaicMonths.Month, doodle: MosaicMonths.Doodle) -> some View {
        let layout = MosaicLayout.chapter(
            month.items.map { MosaicLayout.Moment(id: $0.id, prefersLarge: $0.isFavorite || $0.mediaType == .video, day: $0.localDay) },
            width: width, labelHeight: labelHeight
        )
        let items = Dictionary(uniqueKeysWithValues: month.items.map { ($0.id, $0) })
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text(MosaicMonths.monthName(month.id, now: model.now))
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
            ZStack(alignment: .topLeading) {
                // The layout counts from the left edge; a mosaic reads the same either way, its labels in their language.
                ForEach(layout.blocks, id: \.ids) { slot in
                    Text(MosaicMonths.days(slot.ids.compactMap { items[$0]?.localDay }))
                        .textStyle(.labelCaps)
                        .foregroundStyle(ColorToken.textSecondary.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 6)
                        .frame(width: slot.label.width, height: slot.label.height, alignment: .bottomLeading)
                        .environment(\.layoutDirection, direction)
                        .offset(x: slot.label.minX, y: slot.label.minY)
                        .accessibilityAddTraits(.isHeader)
                }
                ForEach(layout.tiles, id: \.id) { tile in
                    if let item = items[tile.id] {
                        MosaicTile(model: model, item: item, tile: tile, selection: $selection, isLive: isLive, zoom: zoom)
                    }
                }
            }
            .frame(width: width, height: layout.height, alignment: .topLeading)
            .environment(\.layoutDirection, .leftToRight)
            .padding(.top, 2)
        }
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
                .background {
                    MemoryCardOutline()
                        .fill(ColorToken.mosaicFrame.color)
                        .shadow(color: ColorToken.textPrimary.color.opacity(0.14), radius: 4, y: 3)
                }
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
            .background {
                MemoryCardOutline()
                    .fill(ColorToken.mosaicFrame.color)
                    .shadow(color: ColorToken.textPrimary.color.opacity(0.14), radius: 4, y: 3)
            }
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
            .onChange(of: moves && item.mediaType == .photo, initial: true) { _, on in
                withAnimation(on ? .easeInOut(duration: 12).repeatForever(autoreverses: true) : .easeOut(duration: 0.6)) { drifts = on }
            }
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
    }

    /// A little larger than the piece, so the drift and the parallax never show its edge.
    private var picture: some View {
        ZStack {
            // Takes touches, which the filled picture doesn't: holding a video plays it.
            Color.clear.contentShape(Rectangle())
            if let image { Image(uiImage: image).filling() }
        }
        // H.9: the main stream plays; the selfie is drawn over the piece, a still.
        .tileMotion(item.id, isVideo: item.mediaType == .video, still: nil, holds: false)
        .scaleEffect(drifts ? 1.14 : isLive ? 1.06 : 1, anchor: driftAnchor)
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

