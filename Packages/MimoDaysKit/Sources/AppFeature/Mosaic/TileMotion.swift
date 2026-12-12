@preconcurrency import AVFoundation
import Combine
import DesignSystem
import Observation
import Persistence
import SwiftData
import SwiftUI

/// The screens whose tiles move (H.9, Andrew 2026-11-16), each switched in Settings › Appearance.
enum MotionScreen: CaseIterable, Sendable {
    case today
    case memories
    case map
    case search

    var title: Text {
        switch self {
        case .today: Text("Today", bundle: .module)
        case .memories: Text("Memories", bundle: .module)
        case .map: Text("Map", bundle: .module)
        case .search: Text("Search", bundle: .module)
        }
    }
}

/// How many tiles of a screen play at once (Andrew, 2026-11-18); Automatic goes by the iPhone.
enum TilesAtOnce: String, Codable, CaseIterable, Sendable {
    /// N9: no video plays in a tile anywhere; the switches per screen keep their state for when it's back on.
    case off
    case automatic
    case four
    case eight
    case twelve
    case all

    /// Automatic's count: twelve with 8 GB of memory or more (iPhone 15 Pro and later), eight with 6 GB, four below.
    static let deviceDefault: Int = {
        let gigabytes = Double(ProcessInfo.processInfo.physicalMemory) / Double(1 << 30)
        return gigabytes >= 7.5 ? 12 : gigabytes >= 5.5 ? 8 : 4
    }()

    /// Tiles playing at once; fewer while the iPhone is hot.
    func count(thermal: ProcessInfo.ThermalState) -> Int {
        let count = switch self {
        case .off: 0
        case .automatic: Self.deviceDefault
        case .four: 4
        case .eight: 8
        case .twelve: 12
        case .all: Int.max
        }
        switch thermal {
        case .serious: return min(count, 4)
        case .critical: return min(count, 1)
        default: return count
        }
    }

    var title: Text {
        switch self {
        case .off: Text("Off", bundle: .module)
        case .automatic:
            Text("Automatic (\(Self.deviceDefault))", bundle: .module, comment: "Settings › Appearance › Motion: how many videos play at once, chosen by the iPhone; the argument is that number")
        case .four: Text(4, format: .number)
        case .eight: Text(8, format: .number)
        case .twelve: Text(12, format: .number)
        case .all: Text("All on screen", bundle: .module, comment: "Settings › Appearance › Motion: every video on screen plays at once")
        }
    }
}

/// Which screens' video tiles play on their own; all on until switched off.
struct MotionSettings: Codable, Equatable, Sendable {
    var today = true
    var memories = true
    var map = true
    var search = true
    var atOnce = TilesAtOnce.automatic

    init() {}

    /// Settings saved by an earlier version lack the newer keys; those keep their defaults.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        today = try container.decodeIfPresent(Bool.self, forKey: .today) ?? today
        // 1.0.8's Mosaic switch went with the Mosaic to Memories (N28): Memories' own switch rules it now.
        memories = try container.decodeIfPresent(Bool.self, forKey: .memories) ?? memories
        map = try container.decodeIfPresent(Bool.self, forKey: .map) ?? map
        search = try container.decodeIfPresent(Bool.self, forKey: .search) ?? search
        // A count this version doesn't know keeps the default, not the rest of the settings.
        atOnce = (try? container.decodeIfPresent(TilesAtOnce.self, forKey: .atOnce)).flatMap { $0 } ?? atOnce
    }

    subscript(screen: MotionScreen) -> Bool {
        get {
            switch screen {
            case .today: today
            case .memories: memories
            case .map: map
            case .search: search
            }
        }
        set {
            switch screen {
            case .today: today = newValue
            case .memories: memories = newValue
            case .map: map = newValue
            case .search: search = newValue
            }
        }
    }
}

/// One screen's moving tiles: whether they play on their own, and which do - the first videos on screen, as many as
/// Settings › Appearance › Motion says.
///
/// Each tile watches its own slot only: a tile coming on screen or leaving while scrolling redraws the tiles that start
/// or stop playing, not every tile on screen (B4: with all videos on, that redraw made Memories stutter).
@MainActor
@Observable
final class TileMotion {
    /// Whether one moment's tiles play.
    @MainActor @Observable
    final class Slot {
        fileprivate(set) var plays: Bool

        fileprivate init(plays: Bool) {
            self.plays = plays
        }
    }

    /// How many play at once.
    var limit = 4 {
        didSet { if limit != oldValue { update() } }
    }

    /// The screen's setting, and neither Reduce Motion nor Low Power Mode, and the screen in front.
    var isOn = false {
        didSet { if isOn != oldValue { update() } }
    }

    // Watched through the slots only: whether the screen plays at all (above) is the one thing watched here.
    @ObservationIgnored private var onScreen: [UUID] = []
    /// How many tiles show each moment: Today's hero and its tile in the month can both be on screen, and one leaving
    /// doesn't take the other's place.
    @ObservationIgnored private var tiles: [UUID: Int] = [:]
    @ObservationIgnored private var slots: [UUID: Slot] = [:]
    @ObservationIgnored private var playing: Set<UUID> = []

    /// The moment's slot; a tile keeps the same one for as long as the screen lasts.
    func slot(_ id: UUID) -> Slot {
        if let slot = slots[id] { return slot }
        let slot = Slot(plays: playing.contains(id))
        slots[id] = slot
        return slot
    }

    func plays(_ id: UUID) -> Bool {
        slot(id).plays
    }

    func setOnScreen(_ id: UUID, _ isOnScreen: Bool) {
        let count = max(0, tiles[id, default: 0] + (isOnScreen ? 1 : -1))
        tiles[id] = count == 0 ? nil : count
        if count > 0 {
            if !onScreen.contains(id) { onScreen.append(id) }
        } else {
            onScreen.removeAll { $0 == id }
        }
        update()
    }

    /// Only the slots that start or stop playing change.
    private func update() {
        let now: Set<UUID> = isOn ? Set(onScreen.prefix(limit)) : []
        for id in playing.symmetricDifference(now) {
            slots[id]?.plays = now.contains(id)
        }
        playing = now
    }
}

extension EnvironmentValues {
    /// Nil where tiles never move (Movies, Settings).
    @Entry var tileMotion: TileMotion?
    /// Where the tile opens: its touch-and-hold menu's Open.
    @Entry var tileOpen: TileOpen?
}

/// How a tile opens its moment: a link's route, or the button's action.
enum TileOpen {
    case route(MemoriesRoute)
    case action(@MainActor () -> Void)
}

/// A tile's link to its moment: a tap opens it, and so does the touch-and-hold menu's Open.
struct MomentTileLink<Label: View>: View {
    let route: MemoriesRoute
    @ViewBuilder let label: () -> Label

    init(_ route: MemoriesRoute, @ViewBuilder label: @escaping () -> Label) {
        self.route = route
        self.label = label
    }

    var body: some View {
        NavigationLink(value: route) { label().environment(\.tileOpen, .route(route)) }
    }
}

extension View {
    /// The screen's tiles move as its Motion setting says; `isActive` false while another side is in front.
    func tileMotionScreen(_ screen: MotionScreen, isActive: Bool = true) -> some View {
        modifier(TileMotionScreen(screen: screen, isActive: isActive))
    }

    /// A tile that plays its video's main stream on its own where the screen's motion is on, and lifted while held.
    /// `still` is the composed picture under it, whose selfie stays as it is.
    /// `plays` false: only the hold, for a tile that plays its video inside itself (Today's hero, under its frame
    /// and caption); `holds` false: only the playing.
    /// `slot`: where the tile counts on its own, apart from the moment's other tiles (Today's hero).
    func tileMotion(_ id: UUID, isVideo: Bool, still: UIImage?, plays: Bool = true, holds: Bool = true, slot: UUID? = nil) -> some View {
        modifier(TileMotionTile(id: id, isVideo: isVideo, still: still, plays: plays, holds: holds, place: slot ?? id))
    }
}

private struct TileMotionScreen: ViewModifier {
    let screen: MotionScreen
    let isActive: Bool
    @State private var motion = TileMotion()
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var thermal = ProcessInfo.processInfo.thermalState
    @Environment(AppearancePreferences.self) private var preferences: AppearancePreferences?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isOn: Bool {
        isActive && (preferences?.value.motion[screen] ?? true) && !reduceMotion && !lowPower
    }

    private var limit: Int {
        (preferences?.value.motion.atOnce ?? .automatic).count(thermal: thermal)
    }

    func body(content: Content) -> some View {
        content
            .environment(\.tileMotion, motion)
            .onChange(of: isOn, initial: true) { motion.isOn = $1 }
            .onChange(of: limit, initial: true) { motion.limit = $1 }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
            .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification).receive(on: RunLoop.main)) { _ in
                thermal = ProcessInfo.processInfo.thermalState
            }
    }
}

private struct TileMotionTile: ViewModifier {
    let id: UUID
    let isVideo: Bool
    let still: UIImage?
    let plays: Bool
    let holds: Bool
    let place: UUID
    @Environment(\.tileMotion) private var motion
    @Environment(\.mediaLibrary) private var library
    @Environment(\.tileOpen) private var open
    /// The moment this tile counts as on screen for, nil while off screen: each tile counts once, for one moment.
    @State private var registered: UUID?

    private var isOnScreen: Bool { registered != nil }

    private func register(_ new: UUID?, _ motion: TileMotion) {
        guard registered != new else { return }
        if let registered { motion.setOnScreen(registered, false) }
        if let new { motion.setOnScreen(new, true) }
        registered = new
    }

    func body(content: Content) -> some View {
        // Every tile that opens is held for its menu (Andrew, 2026-12-05); not while selecting.
        if holds, let open, let library {
            played(content).modifier(TileMenu(id: id, library: library, open: open))
        } else {
            played(content)
        }
    }

    @ViewBuilder
    private func played(_ content: Content) -> some View {
        if let motion, isVideo, let library {
            content
                .overlay {
                    if plays, isOnScreen, motion.slot(place).plays { TileLoop(id: id, still: still, library: library) }
                }
                .onScrollVisibilityChange(threshold: 0.3) { visible in
                    register(visible ? place : nil, motion)
                }
                .onDisappear { register(nil, motion) }
                // The same tile showing another moment (Today's hero after a new one): the slot moves with it.
                .onChange(of: place) { _, new in
                    if registered != nil { register(new, motion) }
                }
        } else {
            content
        }
    }
}

extension MediaLibrary {
    @MainActor
    func moment(_ id: UUID) -> Moment? {
        var descriptor = FetchDescriptor<Moment>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    /// As the Memory Card's heart does it.
    @MainActor
    func toggleFavorite(_ id: UUID) {
        guard let moment = moment(id) else { return }
        moment.isFavorite.toggle()
        moment.modifiedAt = Date()
        do {
            try context.save()
        } catch {
            context.rollback()
        }
    }
}

/// A video tile going round without sound: the main stream where the tile shows it, the selfie left as the composed
/// picture has it - a still in its window, or its half. Until the stream is ready the picture under it shows.
struct TileLoop: View {
    let id: UUID
    /// The composed picture under the loop: its window is laid over the stream. Nil when the tile draws its selfie
    /// itself (the Mosaic, a day).
    let still: UIImage?
    let library: MediaLibrary
    @State private var video: ViewerMoment.VideoSource?
    @State private var player: ViewerVideoPlayer?
    /// The selfie alone, where the composed picture has an effect standing still in it.
    @State private var selfie: UIImage?

    var body: some View {
        GeometryReader { proxy in
            if let video, let player, player.isReady {
                let bounds = CGRect(origin: .zero, size: proxy.size)
                if let format = video.timing.halves {
                    // The tile fills with the format's frame; the main stream has the first half.
                    let canvas = MomentComposition.fitted(aspect: format.aspectRatio, in: bounds, fit: .fill)
                    let half = HalvesArt.halves(canvas.size).first.offsetBy(dx: canvas.minX, dy: canvas.minY)
                    if let selfie {
                        let other = HalvesArt.halves(canvas.size).second.offsetBy(dx: canvas.minX, dy: canvas.minY)
                        Image(uiImage: selfie).filling().frame(width: other.width, height: other.height).clipped().position(x: other.midX, y: other.midY)
                    }
                    PlayerLayerView(player: player.main, fadesIn: true)
                        .frame(width: half.width, height: half.height)
                        .clipped()
                        .position(x: half.midX, y: half.midY)
                } else {
                    let canvas = MomentComposition.fitted(aspect: video.aspectRatio, in: bounds, fit: .fill)
                    ZStack {
                        PlayerLayerView(player: player.main, fadesIn: true)
                            .frame(width: canvas.width, height: canvas.height)
                            .position(x: canvas.midX, y: canvas.midY)
                        if let still, let window = video.timing.window, video.selfiePath != nil {
                            let rect = PhotoComposer.placement(of: window, in: canvas.size).rect.offsetBy(dx: canvas.minX, dy: canvas.minY)
                            if let selfie {
                                SelfieWindow(media: .image(Image(uiImage: selfie)))
                                    .frame(width: rect.width, height: rect.height)
                                    .position(x: rect.midX, y: rect.midY)
                            } else {
                                Image(uiImage: still)
                                    .filling()
                                    .frame(width: proxy.size.width, height: proxy.size.height)
                                    .mask { WindowShape(rect: rect) }
                                    .shadow(color: .black.opacity(SelfieWindowStyle.shadowOpacity), radius: 3, y: 1)
                            }
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
                VideoPieces(video: video, player: player, size: proxy.size)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task {
            guard let loaded = await library.loop(id, small: true), !Task.isCancelled else { return }
            let player = ViewerVideoPlayer(duration: loaded.video.timing.duration, silent: true)
            await player.load(main: loaded.main, selfie: nil)
            if loaded.video.timing.pieces?.contains(where: \.kind.fillsTheFrame) == true, still != nil || loaded.video.timing.halves != nil, let path = loaded.video.selfiePath {
                let timing = loaded.video.timing, start = timing.timeline.kept.start
                let picture = TilePicture(path: path, look: timing.edits?.look, start: start == 0 ? 0 : max(0, start - timing.selfieOffset))
                selfie = try? await picture.load(library.store, library.thumbnails, maxPixelSize: MemoriesModel.selfiePixels, skipsCancelled: true)
            }
            guard !Task.isCancelled else { return player.stop() }
            video = loaded.video
            self.player = player
            player.play()
        }
        .onDisappear {
            player?.stop()
            player = nil
        }
    }
}

/// Today's hero playing its latest video (Andrew, 2026-11-16): unlike the other tiles, the selfie plays too - in the
/// hero's window, or in its half.
struct HeroVideo: View {
    let player: ViewerVideoPlayer
    let video: ViewerMoment.VideoSource

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            if let halves = video.timing.halves {
                let canvas = MomentComposition.fitted(aspect: halves.aspectRatio, in: bounds, fit: .fill)
                let (first, second) = HalvesArt.halves(canvas.size)
                ZStack(alignment: .topLeading) {
                    half(player.main, first.offsetBy(dx: canvas.minX, dy: canvas.minY))
                    if player.hasSelfie { half(player.selfie, second.offsetBy(dx: canvas.minX, dy: canvas.minY)) }
                }
            } else {
                PlayerLayerView(player: player.main, fadesIn: true)
            }
            VideoPieces(video: video, player: player, size: proxy.size)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func half(_ player: AVPlayer, _ rect: CGRect) -> some View {
        PlayerLayerView(player: player, fadesIn: true)
            .frame(width: rect.width, height: rect.height)
            .clipped()
            .position(x: rect.midX, y: rect.midY)
    }
}

/// TX04: the words, stickers and effects of a video filling a tile of `size`, on the frame they were placed on.
private struct VideoPieces: View {
    let video: ViewerMoment.VideoSource
    let player: ViewerVideoPlayer
    let size: CGSize

    var body: some View {
        if let pieces = video.timing.pieces, !pieces.isEmpty, let item = player.main.currentItem {
            let aspect = video.timing.halves?.aspectRatio ?? video.aspectRatio
            let canvas = MomentComposition.fitted(aspect: aspect, in: CGRect(origin: .zero, size: size), fit: .fill)
            let frame = MomentComposition.piecesFrame(video.timing.format, in: canvas)
            PlayingPieces(pieces: pieces, item: item, timeline: video.timing.timeline)
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
        }
    }
}

/// The selfie window's outline where the composed picture has it: hand-cut and tilted.
private struct WindowShape: View {
    let rect: CGRect

    var body: some View {
        let style = SelfieWindowStyle.self
        SelfieWindowShape()
            .frame(width: rect.width, height: rect.height)
            .rotationEffect(style.tilt)
            .position(x: rect.midX, y: rect.midY)
    }
}

extension MediaLibrary {
    /// A video moment's main stream as a silent loop item, and what places it; its selfie stream too where asked
    /// (Today's hero). A tile (`small`) plays the stream's small copy.
    @MainActor
    func loop(_ id: UUID, withSelfie: Bool = false, small: Bool = false) async -> (video: ViewerMoment.VideoSource, main: AVPlayerItem, selfie: AVPlayerItem?)? {
        var descriptor = FetchDescriptor<Moment>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let moment = try? context.fetch(descriptor).first, moment.mediaType == .video,
              let video = ViewerMoment(moment).video, let mainURL = try? store.url(for: video.mainPath) else { return nil }
        if small, let preview = await LoopPreviews.shared.preview(of: video.mainPath, store: store) {
            if let main = try? await Self.picture(of: preview, edits: video.timing.edits) {
                return (video, await Self.item(main.stream, edits: video.timing.edits, duration: main.duration), nil)
            }
            // A damaged copy: the original plays, and the next ask makes a new one.
            await LoopPreviews.shared.discard(video.mainPath, store: store)
        }
        // A tile that left while its copy was made doesn't load the original.
        guard !Task.isCancelled else { return nil }
        do {
            let edits = video.timing.edits
            let (main, duration) = try await Self.picture(of: mainURL, edits: edits)
            var selfie: AVPlayerItem?
            if withSelfie, let path = video.selfiePath, let selfieURL = try? store.url(for: path),
               let stream = try? await VideoComposer.selfieStream(selfieURL, offset: video.timing.selfieOffset, mainDuration: duration, edits: edits) {
                // A selfie that can't be placed leaves the tile its main picture.
                selfie = await Self.item(stream, edits: edits, duration: duration)
            }
            return (video, await Self.item(main, edits: edits, duration: duration), selfie)
        } catch {
            return nil
        }
    }

    /// A video's picture alone, its kept seconds (N13/N23), and its whole length: the same as a selfie stream with no
    /// offset.
    private static func picture(of url: URL, edits: MomentEdits?) async throws -> (stream: AVComposition, duration: CMTime) {
        let duration = try await AVURLAsset(url: url).load(.duration)
        return (try await VideoComposer.selfieStream(url, offset: 0, mainDuration: duration, edits: edits), duration)
    }

    /// N25: with the moment's look.
    @MainActor private static func item(_ asset: AVAsset, edits: MomentEdits?, duration: CMTime) async -> AVPlayerItem {
        let item = AVPlayerItem(asset: asset)
        item.videoComposition = await VideoComposer.lookComposition(for: asset, edits: edits, duration: duration.seconds)
        return item
    }
}
