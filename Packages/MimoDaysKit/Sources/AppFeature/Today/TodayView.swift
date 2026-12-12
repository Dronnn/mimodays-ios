import Core
import DesignSystem
import Persistence
import StoreKit
import SwiftData
import SwiftUI
import UIKit

/// Today (T01-T07, X01 on iPad): a hello, the latest moment with the capture button on it, the surprise ribbon,
/// this month, On this day and the way into a movie. Nothing here is invented: before the first moment the hero
/// is an empty frame (T01).
struct TodayView: View {
    let model: TodayModel
    @Environment(AppRouter.self) private var router
    @State private var width: CGFloat = 0
    @State private var height: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locksOpen) private var locksOpen
    @Environment(\.layoutDirection) private var readingDirection
    @Environment(\.typefaces) private var typefaces
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.requestReview) private var requestReview
    @Environment(AppLock.self) private var appLock: AppLock?
    @Environment(\.whatsNewShown) private var whatsNewShown
    @Environment(MemoriesPreferences.self) private var memoriesPreferences: MemoriesPreferences?
    @Environment(\.tileMotion) private var motion
    @Environment(\.mediaLibrary) private var library
    /// The hero's latest video, both streams, while Today's motion plays it.
    @State private var heroPlayer: ViewerVideoPlayer?
    @State private var asker = PermissionAsker()
    @Environment(\.permissions) private var permissions
    @State private var heroHalves: CaptureFormat?
    /// P8.5: the day Find moments in Photos is open for.
    @State private var photosDay: Int?
    /// The window Today is in, for the rating ask.
    @State private var todayWindow = WindowProbe.Holder()
    /// N17: the celebration on show.
    @State private var celebrating: Celebration?
    @State private var importsPhotos = false

    var body: some View {
        ScrollView {
            if isWide { wide } else { narrow }
        }
        .onGeometryChange(for: CGSize.self, of: \.size) { size in
            width = size.width
            height = size.height
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(ColorToken.canvas.color.ignoresSafeArea())
        .permissionExplainers(asker)
        .photoDaySuggestions(day: $photosDay)
        .photoImport(isPresented: $importsPhotos)
        .toolbar(.hidden, for: .navigationBar)
        .navigationTitle(Text("Today", bundle: .module))
        .memoriesDestinations(thisYear: Calendar.current.component(.year, from: model.now))
        .task { await model.refresh() }
        // A prompt fires or expires, a pause ends: the ribbon follows without a tap.
        .task(id: model.surpriseChangesAt) {
            guard let date = model.surpriseChangesAt else { return }
            try? await Task.sleep(for: .seconds(max(1, date.timeIntervalSinceNow + 1)))
            guard !Task.isCancelled else { return }
            await model.refresh()
        }
        // A burst of saves (an import, a surprise planned ahead) reads Today once.
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave).debounce(for: .milliseconds(150), scheduler: RunLoop.main)) { _ in
            Task { await model.refresh() }
        }
        // N14.6: a Focus began or ended while Today is open.
        .onReceive(NotificationCenter.default.publisher(for: SurpriseFocus.changed)) { _ in
            Task { await model.refresh() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.refresh() } }
        }
        .task(id: celebrationMoment) { await celebrate() }
        .overlay {
            if let celebrating { CelebrationOverlay(celebration: celebrating) { self.celebrating = nil } }
        }
        .task(id: reviewMoment) { await askForReview() }
        .background(WindowProbe(holder: todayWindow))
        // Midnight, or a new time zone, while Today stays open.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            Task { await model.refresh() }
        }
    }

    // MARK: Layouts

    /// Two columns only where X01 has room for them, iPad landscape; iPad portrait reads better as one column.
    private var isWide: Bool { width >= 1000 }

    /// iPhone (T02) and iPad portrait: one column, the hero and capture first.
    private var narrow: some View {
        VStack(alignment: .leading, spacing: 0) {
            firstScreen
            tips
                .padding(.top, 20)
                .padding(.horizontal, 18)
                .padding(.bottom, 12)
        }
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, minHeight: model.isEmpty ? nil : height, alignment: .top)
    }

    /// With nothing yet (T01) the movie card stands at the bottom of the screen; Leave a tip waits under it, a scroll
    /// away (Andrew, 2026-12-02: the chip stays on an empty Today).
    private var firstScreen: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            greeting(oneLine: false)
                .padding(.top, 18)
            heroAndCapture
                .padding(.top, typeSize.isAccessibilitySize ? 32 : 15)
            ribbon
                .padding(.top, typeSize.isAccessibilitySize ? 20 : 3)
                .frame(maxWidth: .infinity)
            if !model.month.isEmpty {
                monthHeader
                    .padding(.top, 14)
                    .padding(.horizontal, 22)
                monthStrip
            }
            // Every Today board has the movie at the same spot, right under this month; with nothing yet (T01) that
            // is the bottom of the screen. On this day (T06, no hi-fi board) follows it.
            if model.isEmpty { Spacer(minLength: 8) }
            movieCard
                .padding(.top, model.isEmpty ? 0 : 8)
                .padding(.horizontal, 18)
            if showsOnThisDay, let onThisDay = model.onThisDay {
                onThisDaySection(onThisDay)
                    .padding(.top, 32)
                    .padding(.horizontal, 18)
            }
        }
        // On iPhone the wordmark sits up level with the status bar's bottom, as drawn.
        .statusBarLift(13)
        .padding(.bottom, model.isEmpty ? 12 : 0)
        .frame(minHeight: model.isEmpty ? height : nil, alignment: .top)
    }

    /// S09 "On this day on Today".
    private var showsOnThisDay: Bool { memoriesPreferences?.value.onThisDayOnToday ?? true }

    /// iPad landscape (X01): the hero on the left; the ribbon, On this day, this month and the movie on the right.
    private var wide: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            greeting(oneLine: true)
                .padding(.top, 18)
            HStack(alignment: .top, spacing: 40) {
                heroAndCapture
                    .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 24) {
                    ribbon
                    if showsOnThisDay, let onThisDay = model.onThisDay { onThisDaySection(onThisDay) }
                    if !model.month.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            monthHeader
                            monthGrid
                        }
                    }
                    movieCard
                    tips
                }
                .frame(width: 400)
                .padding(.top, 8)
            }
            .padding(.top, 26)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 24)
        .frame(maxWidth: 1180)
        .frame(maxWidth: .infinity)
    }

    /// N16: the tip card when it's due (TT01), then Leave a tip, always last (TT03).
    private var tips: some View {
        VStack(spacing: 14) {
            if model.showsTipCard { TipSuggestionCard(putAway: model.putAwayTipCard) }
            LeaveTipChip(id: "today.leaveTip")
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Header

    /// The wordmark, the Today | Mosaic switch, settings (T02, U10).
    private var header: some View {
        HomeHeader(isWide: isWide)
    }

    /// "WED, NOV 11" and "Your life, in little pieces." with its brush underline and apricot star.
    private func greeting(oneLine: Bool) -> some View {
        let headline = String(appLocalized: "Today headline", bundle: .module)
        let marks = !typeSize.isAccessibilitySize
        // T02's 0.98 line height is tighter than the heading face's own, which one text never draws: each line is its own
        // text, stacked that close. At accessibility sizes lines wrap inside each text, so they keep the font's own.
        let lines = oneLine ? [headline.replacingOccurrences(of: "\n", with: " ")] : headline.components(separatedBy: "\n")
        return VStack(alignment: .leading, spacing: -3) {
            Text(model.now, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                .textStyle(.labelCaps)
                .padding(.leading, 3)
            VStack(alignment: .leading, spacing: typeSize.isAccessibilitySize ? 0 : TextStyle.displayHero.lineGap(for: typeSize, typefaces: typefaces)) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .textStyle(.displayHero)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
                .overlay(alignment: .bottomLeading) {
                    if marks, !oneLine {
                        Icon.markBrush.image
                            .resizable()
                            .frame(width: 196.3, height: 12.9)
                            .foregroundStyle(ColorToken.actionCoral.color)
                            .offset(x: 50, y: 18)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    Icon.markStarSolo.image
                        .resizable()
                        .frame(width: 39.2, height: 40.4)
                        .foregroundStyle(ColorToken.accentApricot.color)
                        .offset(x: oneLine ? 90 : 39, y: oneLine ? -18 : 0)
                }
        }
        .foregroundStyle(ColorToken.textPrimary.color)
        .padding(.leading, isWide ? 12 : 23)
        .padding(.trailing, 60)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: Hero and capture

    @ViewBuilder
    private var heroAndCapture: some View {
        let ring = !typeSize.isAccessibilitySize
        VStack(spacing: 0) {
            hero
                // The marks sit where the picture has them; the hero reads its caption in the app's direction.
                .environment(\.layoutDirection, readingDirection)
                .overlay(alignment: .topTrailing) {
                    mark(.markTicksA, 26.7, 22.5, ColorToken.accentApricot).offset(x: -6, y: -23)
                }
                .overlay(alignment: .topLeading) {
                    mark(.markHatch, 35, 40.2, ColorToken.accentSage).offset(x: -7, y: 142)
                }
                .overlay(alignment: .bottom) {
                    if ring { captureRing.offset(y: 22) }
                }
                .environment(\.layoutDirection, .leftToRight)
                .padding(.horizontal, isWide ? 0 : 12)
            if ring {
                Button(action: capture) {
                    Text(captureTitle).textStyle(.captureLabel).foregroundStyle(ColorToken.textPrimary.color)
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
                .padding(.top, 17)
                addMoment
                    .padding(.top, 2)
                photosSuggestions
            } else {
                Button(action: capture) {
                    HStack(spacing: 10) {
                        Icon.cameraCapture.image.resizable().frame(width: 26, height: 20)
                        Text(captureTitle)
                    }
                }
                .buttonStyle(.primary)
                .accessibilityIdentifier("capture")
                .padding(.horizontal, 20)
                .padding(.top, 20)
                addMoment
                    .padding(.top, 10)
                photosSuggestions
            }
        }
    }

    /// EE01: on a day with no moment yet, the day's photos in Photos.
    @ViewBuilder
    private var photosSuggestions: some View {
        if model.isTodayEmpty {
            PhotosSuggestionsLink { photosDay = model.todayKey }
                .accessibilityIdentifier("today.photosSuggestions")
        }
    }

    /// DD01/DD02: "+ Add a moment" under the camera; its menu writes one (P8.11), logs a mood (P3c), imports from Photos
    /// or opens Journaling Suggestions (P8.12).
    private var addMoment: some View {
        Menu {
            Button { router.open(.write) } label: {
                Label { Text("Write a moment", bundle: .module) } icon: { Icon.glyphText.image }
            }
            .accessibilityIdentifier("addMoment.write")
            // P3c §W7 MD01: just how you feel.
            Button { router.open(.logMood) } label: {
                Label { Text("Log a mood", bundle: .module) } icon: { Icon.glyphMood.image }
            }
            .accessibilityIdentifier("addMoment.mood")
            // P2.3 §X1 VN01: a voice note as a moment of its own.
            Button { router.open(.recordVoice) } label: {
                Label { Text("Voice note", bundle: .module) } icon: { Icon.glyphMic.image }
            }
            .accessibilityIdentifier("addMoment.voice")
            Button { importsPhotos = true } label: {
                Label { Text("Import from Photos", bundle: .module) } icon: { Icon.glyphPhotos.image }
            }
            .accessibilityIdentifier("addMoment.import")
            if router.offersJournaling {
                Button { router.isPickingJournaling = true } label: {
                    Label {
                        Text("Add from Journaling Suggestions", bundle: .module, comment: "P8.12 DD02: Today's Add a moment menu, opens Apple's picker")
                    } icon: { Icon.glyphSparkle.image }
                }
                .accessibilityIdentifier("addMoment.journaling")
            }
        } label: {
            HStack(spacing: 4) {
                Icon.glyphPlus.image
                    .resizable()
                    .frame(width: 14, height: 14)
                    .accessibilityHidden(true)
                Text("Add a moment", bundle: .module)
                    .textStyle(.reviewChip)
            }
            .foregroundStyle(ColorToken.textPrimary.color)
            .padding(.horizontal, 12)
            .frame(minHeight: 30)
            .background(ReviewChipBlob().fill(ColorToken.surfaceChip.color))
            .frame(minHeight: Size.minimumTapTarget)
            .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .accessibilityIdentifier("today.addMoment")
    }

    @ViewBuilder
    private var hero: some View {
        if let latest = model.latest, latest.isLocked, !locksOpen {
            // N27 PL07: the latest moment is locked: its cover, its time.
            MomentTileLink(MemoriesRoute.moment(pager(from: latest.id))) {
                MomentHero(photo: .view(AnyView(LockedCover(discSize: 72))), selfie: nil, caption: model.timeText(latest.captured), isPaper: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Locked moment", bundle: .module))
            .accessibilityIdentifier("today.hero")
        } else if let latest = model.latest {
            MomentTileLink(MemoriesRoute.moment(pager(from: latest.id))) {
                MomentHero(
                    photo: heroPicture(latest),
                    selfie: latest.windowPath.map { heroSelfie($0) },
                    caption: model.timeText(latest.captured),
                    place: latest.place.map { Text($0) },
                    tag: latest.origin == .randomPrompt ? Text("surprise", bundle: .module) : nil,
                    isPaper: latest.mediaType == .text
                )
                // H.9: held, the whole hero lifts; its video plays inside it, under the frame and caption.
                .tileMotion(
                    latest.id, isVideo: latest.mediaType == .video,
                    still: model.image(latest.thumbnailPath, TodayModel.tilePixels), plays: false, slot: Self.heroSlot
                )
            }
            .task(id: heroPlaying) { await playHero() }
            .onDisappear { stopHero() }
            .buttonStyle(.plain)
            .accessibilityLabel(describe(latest, withSelfie: latest.selfiePath != nil))
            .accessibilityIdentifier("today.hero")
        } else {
            EmptyMomentHero(
                title: Text("Your first moment will live here.", bundle: .module),
                scene: Text("what you see", bundle: .module),
                selfie: Text("you", bundle: .module)
            )
            .accessibilityIdentifier("today.emptyHero")
        }
    }

    /// `Capture / Button`: the 84 pt coral disk in a cream ring, half on the hero.
    private var captureRing: some View {
        Button(action: capture) {
            // P4.2: the disk and the camera on it each move a little now and then, on their own.
            ZStack {
                Circle()
                    .fill(LinearGradient.actionCoral)
                    .padding(5)
                    .background(
                        Circle()
                            .fill(ColorToken.surfaceCard.color)
                            .shadow(color: Color(hex: 0x4B2938).opacity(0.16), radius: 7, y: 4)
                    )
                    .livingWobble(.button)
                Icon.cameraCapture.image
                    .resizable()
                    .frame(width: 40.4, height: 31.1)
                    .foregroundStyle(ColorToken.textOnCoral.color)
                    .livingWobble(.icon)
            }
            .frame(width: 94, height: 94)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(captureTitle))
        .accessibilityIdentifier("capture")
    }

    private var captureTitle: LocalizedStringResource {
        if case .ready = model.surprise {
            return LocalizedStringResource("Catch the surprise", bundle: .atURL(Bundle.module.bundleURL))
        }
        if model.isEmpty {
            return LocalizedStringResource("Catch your first moment", bundle: .atURL(Bundle.module.bundleURL))
        }
        return LocalizedStringResource("Catch a moment", bundle: .atURL(Bundle.module.bundleURL))
    }

    private func capture() {
        router.open(.capture(promptID: model.captureRequest()))
    }

    // MARK: Surprise ribbon

    private var ribbon: some View {
        SurpriseRibbon(status: model.surprise, now: model.now) {
            switch model.surprise {
            case .ready: capture()
            case .paused: Task { await model.resume() }
            case .off:
                Task {
                    if await !model.turnOn(request: { await asker.request($0, using: permissions) }), let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            case .onItsWay, .passed, .later, .retryFailed, .focus: break
            }
        }
        .padding(.horizontal, isWide ? 0 : 18)
    }

    // MARK: This month

    private var monthHeader: some View {
        Button { router.open(.tab(.memories)) } label: {
            HStack {
                Text("Your \(model.now.formatted(.dateTime.month(.wide).locale(AppLanguage.shared.locale)))", bundle: .module)
                    .textStyle(.displaySection)
                    .foregroundStyle(ColorToken.textPrimary.color)
                Spacer(minLength: 8)
                Icon.glyphChevron.image
                    .resizable()
                    .frame(width: 20, height: 20)
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .flipsForRightToLeftLayoutDirection(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topLeading) {
            mark(.markTicksB, 22.5, 16.7, ColorToken.accentCoralMark).offset(x: -10, y: -15)
        }
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("today.month")
    }

    /// Four hand-cut tile shapes in turn, scrolling sideways.
    private var monthStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 2) {
                ForEach(Array(model.month.enumerated()), id: \.element.id) { index, moment in
                    let style = StripTile.styles[index % StripTile.styles.count]
                    MomentTileLink(MemoriesRoute.moment(pager(from: moment.id))) {
                        StripTile(
                            image: model.image(moment.thumbnailPath, TodayModel.tilePixels), style: style,
                            // Playing in the hero: its tile doesn't play it a second time.
                            id: moment.id, isVideo: moment.mediaType == .video && moment.id != heroPlaying,
                            paper: moment.mediaType == .text ? .some(moment.excerpt) : nil, paperFace: moment.paperFace,
                            isCovered: moment.isLocked && !locksOpen
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(describe(moment, withSelfie: false))
                }
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 6)
        }
        .scrollIndicators(.hidden)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("today.strip")
    }

    /// X01: up to eight hand-cut tiles, four across.
    private var monthGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 4) {
            ForEach(model.month.prefix(8)) { moment in
                // Each opens its card, as the iPhone's strip does (Andrew, 2026-11-16).
                MomentTileLink(MemoriesRoute.moment(pager(from: moment.id))) {
                    let image = model.image(moment.thumbnailPath, TodayModel.tilePixels)
                    Color(hex: 0xC9B8AA)
                        .aspectRatio(1, contentMode: .fit)
                        .overlay {
                            if moment.isLocked, !locksOpen {
                                LockedCover(discSize: 34)
                            } else if moment.mediaType == .text {
                                PaperTileFace(excerpt: moment.excerpt.map { String($0.prefix(TextMoment.tileExcerptLimit)) }, face: moment.paperFace)
                            } else if let image {
                                Image(uiImage: image).filling()
                            }
                        }
                        // The hero already plays this one: one slot, one player (rev-app 20).
                        .tileMotion(moment.id, isVideo: moment.mediaType == .video && !(moment.isLocked && !locksOpen), still: image, plays: moment.id != heroPlaying)
                        .clipShape(StripTile.shape(moment.captured.instant))
                        .background(StripTile.shadow(StripTile.shape(moment.captured.instant)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(describe(moment, withSelfie: false))
                .accessibilityIdentifier("today.monthTile")
            }
        }
    }

    // MARK: On this day

    private func onThisDaySection(_ day: OnThisDay) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("On this day", bundle: .module)
                .textStyle(.displaySection)
                .foregroundStyle(ColorToken.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, isWide ? 0 : 6)
            NavigationLink(value: MemoriesRoute.onThisDay) {
                OnThisDayCard(
                    image: model.image(day.cover.picturePath, TodayModel.heroPixels),
                    // Fewer lines than the hero: the card is lower and its caption takes the bottom.
                    paper: day.cover.mediaType == .text
                        ? PaperHero(
                            title: day.cover.paperFace == nil ? day.cover.title : nil, excerpt: day.cover.excerpt, face: day.cover.paperFace,
                            excerptLines: typeSize >= .xLarge ? 1 : 2
                        ) : nil,
                    caption: Text("Years ago and count: \(Text(yearsAgo(day.yearsAgo))) · \(Text("\(day.count) moments", bundle: .module))", bundle: .module)
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("today.onThisDay")
        }
    }

    private func yearsAgo(_ years: Int) -> LocalizedStringResource {
        LocalizedStringResource("\(years) years ago", bundle: .atURL(Bundle.module.bundleURL))
    }

    // MARK: Movie

    private var movieCard: some View {
        Button { router.open(.newMovie(nil)) } label: {
            HStack(spacing: 0) {
                Icon.glyphFilm.image
                    .resizable()
                    .frame(width: 42, height: 36)
                    .foregroundStyle(ColorToken.textLink.color)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Make my movie", bundle: .module)
                        .textStyle(.cardTitle)
                        .foregroundStyle(ColorToken.textPrimary.color)
                    Group {
                        if model.isEmpty {
                            Text("Your story starts with one moment", bundle: .module)
                        } else {
                            Text("\(model.count) moments saved", bundle: .module)
                        }
                    }
                    .textStyle(.rowCaption)
                    .foregroundStyle(ColorToken.textBody.color)
                }
                .padding(.leading, 18)
                Spacer(minLength: 8)
                // Nothing to open yet: no chevron (T01).
                if !model.isEmpty {
                    Icon.glyphChevron.image
                        .resizable()
                        .frame(width: 20, height: 20)
                        .foregroundStyle(ColorToken.textPrimary.color)
                        .flipsForRightToLeftLayoutDirection(true)
                }
            }
            .padding(.leading, 23)
            .padding(.trailing, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 65, alignment: .leading)
            .background(MovieBlob().fill(ColorToken.accentPeach.color))
            .contentShape(Rectangle())
        }
        // T01 dims the whole card to 0.6 once; the plain style would dim a disabled label again.
        .buttonStyle(MovieCardButtonStyle())
        .disabled(model.isEmpty)
        .opacity(model.isEmpty ? 0.6 : 1)
        .accessibilityIdentifier("today.movie")
        .overlay(alignment: .topTrailing) {
            mark(.markTicksC, 34.8, 21.7, ColorToken.accentCoralMark).offset(x: 14, y: -9)
        }
    }

    // MARK: Rating (N15)

    /// A milestone to ask at, while Today is what's in front: not under the camera, Write a moment,
    /// Settings, Find moments in Photos, What's New or App Lock.
    /// Today is what's in front: nothing over it, the app open and unlocked.
    private var todayInFront: Bool {
        router.selectedTab == .today && router.capture == nil && router.writing == nil
            && !router.isSettingsPresented && photosDay == nil && !whatsNewShown && (appLock.map { !$0.isLocked && !$0.isCovered } ?? true)
            && scenePhase == .active
    }

    /// N15: the rating comes only after a celebration (CC05).
    private var reviewMoment: ReviewAsk.Milestone? {
        guard todayInFront, celebrating == nil, model.celebrationDue == nil else { return nil }
        return model.reviewDue
    }

    private var celebrationMoment: Celebration? {
        guard todayInFront, celebrating == nil else { return nil }
        return model.celebrationDue
    }

    /// N17: a moment after the camera or Review has gone, over Today.
    private func celebrate() async {
        guard let celebration = celebrationMoment else { return }
        try? await Task.sleep(for: .seconds(0.6))
        guard !Task.isCancelled, celebrationMoment == celebration, !somethingPresented, model.celebrated(celebration) else { return }
        celebrating = celebration
    }

    /// The system's own prompt; it may show nothing. A moment after a cover has gone, not as it goes.
    private func askForReview() async {
        guard let milestone = reviewMoment else { return }
        try? await Task.sleep(for: .seconds(1.5))
        // Another window (iPad) may have asked meanwhile: only the one that claims it asks.
        guard !Task.isCancelled, reviewMoment == milestone, !somethingPresented, model.reviewAsked(milestone) else { return }
        requestReview()
    }

    /// Anything presented over Today's own window (a sheet, a picker, an import on from it), or Today out of its
    /// window: Today isn't what's in front. Another iPad window's sheets don't count.
    private var somethingPresented: Bool {
        guard let root = todayWindow.window?.rootViewController else { return true }
        return root.presentedViewController != nil
    }

    // MARK: Helpers

    private func pager(from id: UUID) -> MomentPager { model.pager(from: id) }

    /// H.9: a video's main stream plays in the hero; its selfie window stays a still.
    private func heroPicture(_ latest: MomentSummary) -> HeroMedia {
        // II06: the latest moment written in words is paper with them.
        if latest.mediaType == .text {
            return .view(AnyView(PaperHero(title: latest.paperFace == nil ? latest.title : nil, excerpt: latest.excerpt, face: latest.paperFace)))
        }
        guard latest.mediaType == .video, let image = model.image(latest.picturePath, TodayModel.heroPixels) else {
            return media(latest.picturePath, TodayModel.heroPixels)
        }
        return .view(AnyView(
            Image(uiImage: image).filling()
                .overlay { if let heroPlayer, heroPlayer.isReady { HeroVideo(player: heroPlayer, halves: heroHalves) } }
        ))
    }

    /// The hero's selfie window: its still, with the selfie stream playing over it while the hero plays.
    private func heroSelfie(_ path: String) -> HeroMedia {
        guard let heroPlayer, heroPlayer.isReady, heroPlayer.hasSelfie, let image = model.image(path, TodayModel.selfiePixels) else {
            return media(path, TodayModel.selfiePixels)
        }
        return .view(AnyView(Image(uiImage: image).filling().overlay { PlayerLayerView(player: heroPlayer.selfie, fadesIn: true).allowsHitTesting(false) }))
    }

    /// The hero's own place among the playing ones: its tile in the month has the moment's.
    private static let heroSlot = UUID()

    /// H.9: the latest moment's video while Today's motion plays it (on screen, among the four, motion on).
    private var heroPlaying: UUID? {
        guard let latest = model.latest, latest.mediaType == .video, motion?.plays(Self.heroSlot) == true else { return nil }
        return latest.id
    }

    /// Both streams, silent, round and round (Andrew, 2026-11-16: the hero is the one tile whose selfie plays).
    private func playHero() async {
        stopHero()
        guard let id = heroPlaying, let library, let loaded = await library.loop(id, withSelfie: true), !Task.isCancelled else { return }
        let player = ViewerVideoPlayer(duration: loaded.video.timing.duration, silent: true)
        await player.load(main: loaded.main, selfie: loaded.selfie)
        guard !Task.isCancelled else { return player.stop() }
        heroHalves = loaded.video.timing.halves
        heroPlayer = player
        player.play()
    }

    private func stopHero() {
        heroPlayer?.stop()
        heroPlayer = nil
    }

    private func media(_ path: String?, _ size: Int) -> HeroMedia {
        model.image(path, size).map { .image(Image(uiImage: $0)) } ?? .placeholder
    }

    /// "Photo, Today, 2:37 PM, Yerevan, with selfie" (A07).
    private func describe(_ moment: MomentSummary, withSelfie: Bool) -> Text {
        // N27: covered, it says only that it's locked, with its time; nothing it holds.
        if moment.isLocked, !locksOpen {
            return Text("Locked moment", bundle: .module, comment: "N27: VoiceOver name of a locked moment's cover") + Text(verbatim: ", ") + model.timeText(moment.captured)
        }
        var text = MemoryTile.kind(moment.mediaType, face: moment.paperFace)
        text = text + Text(verbatim: ", ") + model.timeText(moment.captured)
        if let excerpt = moment.excerpt { text = text + Text(verbatim: ", ") + Text(excerpt) }
        if let place = moment.place { text = text + Text(verbatim: ", ") + Text(place) }
        if moment.origin == .randomPrompt { text = text + Text(verbatim: ", ") + Text("surprise", bundle: .module) }
        if withSelfie { text = text + Text(verbatim: ", ") + Text("with selfie", bundle: .module) }
        return text
    }

    private func mark(_ icon: Icon, _ width: CGFloat, _ height: CGFloat, _ color: ColorToken) -> some View {
        icon.image
            .resizable()
            .frame(width: width, height: height)
            .foregroundStyle(color.color)
            .accessibilityHidden(true)
    }
}

private struct MovieCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Hands over the window it's in.
private struct WindowProbe: UIViewRepresentable {
    @MainActor final class Holder { weak var window: UIWindow? }

    let holder: Holder

    func makeUIView(context: Context) -> Probe { Probe(holder: holder) }

    func updateUIView(_ view: Probe, context: Context) {}

    final class Probe: UIView {
        let holder: Holder

        init(holder: Holder) {
            self.holder = holder
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            holder.window = window
        }
    }
}
