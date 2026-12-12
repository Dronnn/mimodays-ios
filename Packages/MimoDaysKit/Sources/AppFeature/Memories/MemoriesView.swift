import Core
import DesignSystem
import Persistence
import SwiftData
import SwiftUI

/// Memories (M01, M01e): every moment as the Mosaic, month by month (N28), or the calendar. Each moment is grouped
/// on the day it was where it was taken (§H20), so a trip abroad keeps its own dates.
struct MemoriesView: View {
    @Bindable var model: MemoriesModel
    /// The Mosaic's own tiles: the main picture and the selfie apart.
    let mosaic: MemoriesModel
    @State private var width: CGFloat = 0
    /// U16: the Mosaic moves only while it's on screen.
    @State private var isShown = false
    @State private var scrollProgress = ScrollProgress()
    /// The moments changed while another tab was in front.
    @State private var isStale = true
    @Environment(\.tileMotion) private var motion
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    /// M13: the moments ticked while selecting; nil when not selecting.
    @State private var selection: Set<UUID>?
    /// E05 from M01e.
    @State private var importsPhotos = false
    /// M08/M09 here rather than on a screen of its own (Andrew, 2026-11-15).
    @State private var search: SearchModel
    @State private var isSearching: Bool
    @State private var showsFilters = false
    @FocusState private var isSearchFocused: Bool
    @Namespace private var searchSpace

    init(model: MemoriesModel, mosaic: MemoriesModel, selection: Set<UUID>? = nil, search: SearchModel? = nil) {
        self.model = model
        self.mosaic = mosaic
        _selection = State(initialValue: selection)
        _search = State(initialValue: search ?? SearchModel(library: model.library))
        _isSearching = State(initialValue: search != nil)
    }

    /// N28: the months of the Mosaic, newest or oldest first as shown.
    private var months: [Int] {
        mosaic.rows.compactMap { row -> Int? in if case let .month(key, _) = row { key } else { nil } }
    }

    private var showsScrubber: Bool {
        model.mode == .timeline && selection == nil && !isSearching && months.count >= MonthScrubber.fewestMonths
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                // B6: selecting moves nothing: the bar lies over the header's buttons, only ticks come onto the tiles.
                if !isSearching {
                    header
                        .allowsHitTesting(selection == nil)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if isSearching { SearchResults(model: search) }
                // M01e keeps the switch and the search too (9.16).
                if model.isLoaded, !isSearching {
                    SegmentedControl(selection: $model.mode, options: [.timeline, .calendar]) { mode in
                        switch mode {
                        case .timeline: Text("Timeline", bundle: .module)
                        case .calendar: Text("Calendar", bundle: .module)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 21)
                    .allowsHitTesting(selection == nil)
                    .accessibilityIdentifier("memories.mode")
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    if model.mode == .timeline, !model.isEmpty {
                        shortcuts
                            .padding(.top, 12)
                            .allowsHitTesting(selection == nil)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                // The results take the list's place; until then the moments stay under the field.
                if !(isSearching && search.isSearching) {
                    if model.isEmpty, model.mode == .timeline {
                        emptyState
                            .padding(.top, 56)
                    } else {
                        moments
                    }
                }
            }
            .scrollTargetLayout()
            // On iPhone the buttons sit level with the status bar's bottom, as drawn.
            .statusBarLift(isSearching ? 0 : 9)
            .padding(.bottom, 24)
            .frame(maxWidth: 1180)
            .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = min($0, 1180) }
        // The date tab stands in for the scroll bar (Andrew, 2026-12-05).
        .scrollIndicators(showsScrubber ? .hidden : .automatic)
        .overlay(alignment: .trailing) {
            // N28: the date tab to jump through the months, once there are a few.
            if showsScrubber {
                MonthScrubber(months: months, progress: scrollProgress) { month in
                    model.scrolledRow = month
                }
                // Its way starts under the header's controls and chips.
                .padding(.top, 206)
                .padding(.bottom, 16)
            }
        }
        .scrollPosition(id: $model.scrolledRow, anchor: .top)
        .onScrollGeometryChange(for: CGSize.self) { geometry in
            // Near the bottom every row is laid out, so this distance is the real one.
            let toBottom = geometry.contentSize.height + geometry.contentInsets.bottom - geometry.containerSize.height - geometry.contentOffset.y
            return CGSize(width: geometry.containerSize.height, height: toBottom.rounded())
        } action: { _, value in
            scrollProgress.scrolled(toBottom: value.height, visible: value.width)
        }
        .environment(\.monthProgress, scrollProgress)
        .onChange(of: months, initial: true) { scrollProgress.months = $1 }
        .scrollDismissesKeyboard(isSearching ? .immediately : .automatic)
        .background(ColorToken.canvas.color.ignoresSafeArea())
        // The title names the way back from a day; the bar itself stays hidden here.
        .navigationTitle(Text("Memories", bundle: .module))
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(selection == nil ? .automatic : .hidden, for: .tabBar)
        .safeAreaInset(edge: .top, spacing: 0) {
            if isSearching {
                searchBar.clearOfBareTopEdge()
            }
        }
        .overlay(alignment: .top) {
            if selection != nil {
                SelectBar(selection: $selection, all: model.allIDs)
                    .clearOfBareTopEdge()
                    .transition(.opacity)
            }
        }
        .sheet(isPresented: $showsFilters) { SearchFiltersSheet(model: search) }
        // Into and out of selecting, however it's left (Cancel, a delete, the mode switch).
        .animation(.snappy, value: selection == nil)
        .memoriesSelectActions(model: model, selection: $selection)
        .photoImport(isPresented: $importsPhotos)
        .onChange(of: model.mode) { selection = nil }
        .memoriesDestinations(thisYear: model.today / 10_000)
        .navigationDestination(for: MemoriesTabRoute.self) { route in
            switch route {
            case .favorites: FavoritesView(model: model)
            }
        }
        // Coming back to the tab reads the moments again only if something changed meanwhile: reading them all while
        // the tab bar's glass slides over froze it (B4).
        .task { if isStale { refresh() } }
        .onAppear { isShown = true }
        .onDisappear { isShown = false }
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { _ in
            if isShown { refresh() } else { isStale = true }
            if isSearching { search.refresh() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { if isShown { refresh() } else { isStale = true } }
        }
    }

    /// The Mosaic follows Memories' order (S09).
    private func refresh() {
        isStale = false
        model.refresh()
        mosaic.newestFirst = model.newestFirst
        mosaic.refresh(as: model)
    }

    /// The timeline or the calendar.
    @ViewBuilder
    private var moments: some View {
        switch model.mode {
        case .timeline:
            MosaicMonths(model: mosaic, width: width, selection: $selection, isLive: isShown && motion?.isOn == true)
        case .calendar:
            MemoriesCalendarView(model: model)
                .padding(.top, 12)
        }
    }

    // MARK: Search

    /// The field and Cancel, the chips under them; the list scrolls beneath.
    private var searchBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            SearchBar(query: $search.query, isFocused: $isSearchFocused, namespace: searchSpace, cancel: endSearch)
            SearchChips(model: search) {
                isSearchFocused = false
                showsFilters = true
            }
            .transition(.opacity.combined(with: .offset(y: -10)))
        }
        .padding(.bottom, 8)
        .background(ColorToken.canvas.color.ignoresSafeArea())
        .onAppear { isSearchFocused = true }
    }

    private func startSearch() {
        search.refresh()
        withAnimation(Self.searchMotion) { isSearching = true }
    }

    private func endSearch() {
        isSearchFocused = false
        withAnimation(Self.searchMotion) { isSearching = false }
        search.query = ""
        search.filters = SearchFilters()
    }

    private static let searchMotion = Animation.smooth(duration: 0.4)

    // MARK: Header

    /// Select (coral text), search and settings in ringed circles, then "Memories" with its brush underline and
    /// apricot star.
    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            // Kept in place while selecting, under the select bar (B6).
            do {
                HStack(spacing: 0) {
                    Spacer()
                    if model.isLoaded, !model.isEmpty, model.mode == .timeline {
                        SelectButton(selection: $selection, id: "memories.select")
                            .padding(.trailing, 14)
                    }
                    Button(action: startSearch) {
                        Icon.glyphSearch.image
                            .resizable()
                            .frame(width: 22, height: 22)
                            .matchedGeometryEffect(id: SearchMorph.glyph, in: searchSpace)
                            .foregroundStyle(ColorToken.textPrimary.color)
                            .frame(width: 40, height: 40)
                            .background {
                                Circle()
                                    .strokeBorder(ColorToken.textPrimary.color, lineWidth: 1.3)
                                    .matchedGeometryEffect(id: SearchMorph.shape, in: searchSpace)
                            }
                            .frame(width: Size.minimumTapTarget, height: Size.minimumTapTarget)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Search", bundle: .module))
                    .accessibilityIdentifier("memories.search")
                    Button { router.open(.settings) } label: {
                        Icon.glyphGear.image
                            .resizable()
                            .frame(width: 22, height: 22)
                            .foregroundStyle(ColorToken.textPrimary.color)
                            .frame(width: 40, height: 40)
                            .overlay(Circle().strokeBorder(ColorToken.textPrimary.color, lineWidth: 1.3))
                            .frame(width: Size.minimumTapTarget, height: Size.minimumTapTarget)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Settings", bundle: .module))
                    .accessibilityIdentifier("settings")
                }
                .padding(.trailing, 19)
                .opacity(selection == nil ? 1 : 0)
                .accessibilityHidden(selection != nil)
            }
            Text("Memories", bundle: .module)
                .textStyle(.screenTitle)
                .foregroundStyle(ColorToken.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
                .overlay(alignment: .bottomLeading) {
                    Icon.markBrush.image
                        .resizable()
                        .frame(width: 160, height: 10.5)
                        .foregroundStyle(ColorToken.actionCoral.color)
                        .offset(x: 3, y: 10)
                        .accessibilityHidden(true)
                }
                .overlay(alignment: .topTrailing) {
                    Icon.markStarSolo.image
                        .resizable()
                        .frame(width: 28, height: 28.9)
                        .foregroundStyle(ColorToken.accentApricot.color)
                        .offset(x: 33, y: -4)
                        .accessibilityHidden(true)
                }
                .padding(.leading, 23)
                .accessibilityAddTraits(.isHeader)
        }
    }

    /// Chips under the switch: Favorites, Collections, On this day.
    private var shortcuts: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                NavigationLink(value: MemoriesTabRoute.favorites) {
                    chip(.glyphHeart, Text("Favorites", bundle: .module))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("memories.favorites")
                NavigationLink(value: MemoriesRoute.collections) {
                    chip(.glyphCollectionsChip, Text("Collections", bundle: .module))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("memories.collections")
                NavigationLink(value: MemoriesRoute.onThisDay) {
                    // `Chip / On this day`: the apricot star mark, not a glyph.
                    chip(.markStarSmall, Text("On this day", bundle: .module), size: CGSize(width: 16, height: 16.5), tint: ColorToken.accentApricot.color)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("memories.onThisDay")
            }
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden)
    }

    private func chip(_ icon: Icon, _ title: Text, size: CGSize = CGSize(width: 15, height: 15), tint: Color? = nil) -> some View {
        HStack(spacing: 6) {
            icon.image
                .resizable()
                .frame(width: size.width, height: size.height)
                .foregroundStyle(tint ?? ColorToken.textPrimary.color)
                .accessibilityHidden(true)
            title
                .textStyle(.reviewChip)
        }
        .foregroundStyle(ColorToken.textPrimary.color)
        .padding(.horizontal, 13)
        .frame(minHeight: 34)
        .background(ReviewChipBlob().fill(ColorToken.surfaceChip.color))
        .frame(minHeight: Size.minimumTapTarget)
        .contentShape(Rectangle())
    }

    // MARK: Months and days

    /// "TODAY · WED, NOV 11", "YESTERDAY · TUE, NOV 10", "MON, NOV 9"; years only when it isn't this one. Shrink's
    /// days and P3.5's Choose videos.
    static func dayLabel(_ key: Int, now: Date, calendar: Calendar) -> Text {
        let date = dayDate(key)
        let today = LocalDay(now, in: calendar.timeZone).key
        var format = Date.FormatStyle(timeZone: .gmt).weekday(.abbreviated).month(.abbreviated).day()
        if key / 10_000 != today / 10_000 { format = format.year() }
        let text = Text(date, format: format)
        if key == today { return Text("Day label today: \(text)", bundle: .module) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           key == LocalDay(yesterday, in: calendar.timeZone).key {
            return Text("Day label yesterday: \(text)", bundle: .module)
        }
        return text
    }

    /// Noon UTC on that day: formatted in UTC it stays the same day whatever the device's zone.
    static func dayDate(_ key: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar.date(from: DateComponents(year: key / 10_000, month: key / 100 % 100, day: key % 100, hour: 12)) ?? .distantPast
    }

    static func monthDate(_ key: Int) -> Date { dayDate(key * 100 + 1) }

    // MARK: Empty

    /// M01e: what will be here, and the ways to start.
    private var emptyState: some View {
        VStack(spacing: 0) {
            ExplainerArt(glyph: .tabMemories)
            Text("No memories yet", bundle: .module)
                .textStyle(.emptyTitle)
                .foregroundStyle(ColorToken.textPrimary.color)
                .padding(.top, 16)
                .accessibilityAddTraits(.isHeader)
            Text("Moments you capture on Today show up here, grouped by day.", bundle: .module)
                .textStyle(.body)
                .foregroundStyle(ColorToken.textBody.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
                .padding(.horizontal, 34)
            Button { router.open(.capture(promptID: nil)) } label: {
                Text("Catch a moment", bundle: .module)
            }
            .buttonStyle(.primary)
            .padding(.horizontal, 20)
            .padding(.top, 21)
            .accessibilityIdentifier("memories.capture")
            Button { importsPhotos = true } label: { Text("Import from Photos", bundle: .module) }
                .buttonStyle(.text)
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .accessibilityIdentifier("memories.import")
        }
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
    }
}

/// M13: an empty circle on each tile; a ticked one gets a coral check and a coral border.
struct SelectionMark: View {
    let isOn: Bool
    /// The tile's own hand-cut shape: the ring follows its edge.
    let shape: AnyShape

    var body: some View {
        // Twice as wide and clipped to the shape: 3 pt inside the tile's edge, wherever it bends.
        shape
            .stroke(isOn ? ColorToken.actionCoral.color : .clear, lineWidth: 6)
            .clipShape(shape)
            .overlay(alignment: .bottomTrailing) {
                ZStack {
                    Circle().fill(isOn ? ColorToken.actionCoral.color : ColorToken.mediaScrim.color)
                    Circle().strokeBorder(ColorToken.mediaFrame.color, lineWidth: 2)
                    if isOn { Icon.glyphCheck.image.resizable().frame(width: 16, height: 16).foregroundStyle(ColorToken.mediaFrame.color) }
                }
                .frame(width: 26, height: 26)
                .padding(7)
            }
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityHidden(true)
    }
}

/// `Badge / Voice`: a mic on a dark disc, offset like the favourite's heart - tiles and Day cards.
struct VoiceBadge: View {
    var body: some View {
        // The asset has room around the mic: drawn 27.3 pt so the mic itself is 14 x 20, as designed.
        Icon.glyphMic.image
            .resizable()
            .frame(width: 27.3, height: 27.3)
            .frame(width: 14, height: 20)
            .foregroundStyle(.white)
            .offset(x: MemoryTile.badgeOffset, y: MemoryTile.badgeOffset)
            .frame(width: 26, height: 26)
            .background(Circle().fill(ColorToken.mediaScrim.color))
            .accessibilityHidden(true)
    }
}

/// `Moment / Tile`: the composed thumbnail in one of the strip's hand-cut shapes, its selfie window included, with a heart for a favourite,
/// a mic for a voice note and the length of a video.
struct MemoryTile: View {
    let item: MemoryItem
    let detail: TileDetail?
    let image: UIImage?
    /// Select mode: the mic steps left of the selection circle (M13).
    var leavesRoomForMark = false
    /// F05's small tiles: the video's length goes top left, clear of the selection circle (the mic steps aside too);
    /// they don't show the favourite heart, which lives there.
    var videoBadgeAtTop = false
    /// P8.6: the movie picker marks Live Photos, whose motion plays in the movie; browsing doesn't.
    var showsLivePhoto = false
    /// The tile badges' deliberate offset of their glyph from the disc's centre (design: 5 pt right and down).
    static let badgeOffset: CGFloat = 5
    @Environment(\.locksOpen) private var locksOpen

    var body: some View {
        // N27 PL07: locked, and the pattern not drawn yet.
        if item.isLocked, !locksOpen {
            LockedCover(discSize: 34)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(StripTile.shape(item.capturedAt))
                .background(StripTile.shadow(StripTile.shape(item.capturedAt)))
                .accessibilityIdentifier("memories.tile")
        } else {
            tile
        }
    }

    private var tile: some View {
        Color(hex: 0xC9B8AA)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if item.mediaType == .text {
                    PaperTileFace(excerpt: detail?.excerpt, face: item.paperFace)
                } else if let image {
                    Image(uiImage: image).filling()
                }
            }
            .tileMotion(item.id, isVideo: item.mediaType == .video, still: image)
            .clipShape(StripTile.shape(item.capturedAt))
            .background(StripTile.shadow(StripTile.shape(item.capturedAt)))
            .overlay(alignment: .topLeading) {
                if item.isFavorite, !videoBadgeAtTop {
                    // `Badge / Favorite`: the heart sits 5 pt right of and below the disc's centre, past its
                    // edge - on purpose, never centred (Andrew, 2026-11-14).
                    HeartShape()
                        .fill(ColorToken.actionCoral.color)
                        .frame(width: 20, height: 18)
                        .offset(x: Self.badgeOffset, y: Self.badgeOffset)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(ColorToken.mediaFrame.color))
                        .padding(7)
                }
            }
            .overlay(alignment: videoBadgeAtTop ? .topLeading : .bottomLeading) {
                if let duration = detail?.duration {
                    VideoBadge(duration: duration)
                        .padding(videoBadgeAtTop ? 6 : 7)
                } else if showsLivePhoto, detail?.isLivePhoto == true {
                    LiveBadge().scaleEffect(0.85, anchor: videoBadgeAtTop ? .topLeading : .bottomLeading).padding(6)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if detail?.hasVoiceNote == true {
                    VoiceBadge()
                        .padding(7)
                        .padding(.trailing, leavesRoomForMark || videoBadgeAtTop ? 29 : 0)
                }
            }
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isImage)
            .accessibilityIdentifier("memories.tile")
    }

    /// The first word of a tile's VoiceOver description; "Mood: Calm" for a mood alone (P3c).
    static func kind(_ type: MediaType, face: PaperFace? = nil) -> Text {
        if let mood = face?.mood { return Text("Mood: \(mood.name)", bundle: .module) }
        if face == .voice { return Text("Voice note", bundle: .module) }
        return switch type {
        case .video: Text("Video", bundle: .module)
        case .text: Text("Written moment", bundle: .module)
        default: Text("Photo", bundle: .module)
        }
    }

    /// "Video, 6:42 PM, surprise, favorite, voice note".
    private var label: Text {
        var clock = Date.FormatStyle(date: .omitted, time: .shortened)
        clock.timeZone = item.captured.timeZone
        var text = showsLivePhoto && detail?.isLivePhoto == true ? Text("Live Photo", bundle: .module) : MemoryTile.kind(item.mediaType, face: item.paperFace)
        text = text + Text(verbatim: ", ") + Text(item.capturedAt, format: clock)
        // P8.11: the words are read too.
        if let excerpt = detail?.excerpt { text = text + Text(verbatim: ", ") + Text(excerpt) }
        if item.origin == .randomPrompt { text = text + Text(verbatim: ", ") + Text("surprise", bundle: .module) }
        if item.isFavorite { text = text + Text(verbatim: ", ") + Text("Description is favorite", bundle: .module) }
        if detail?.hasVoiceNote == true { text = text + Text(verbatim: ", ") + Text("Description has voice note", bundle: .module) }
        return text
    }
}
