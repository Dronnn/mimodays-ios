@preconcurrency import AVFoundation
import Core
import DesignSystem
import Persistence
import Photos
import SwiftData
import SwiftUI

/// Keeps the viewer's model while it's on screen; any screen can open it from a `MomentPager`.
struct MomentViewerScreen: View {
    let pager: MomentPager
    @Environment(\.mediaLibrary) private var library
    @Environment(\.mosaicZoom) private var mosaicZoom

    var body: some View {
        if let library {
            if pager.origin == .mosaic, let mosaicZoom {
                // U40: the piece grows into the card, the Mosaic dimming behind; closing shrinks it back.
                ModelHost({ MomentViewerModel(pager: pager, library: library) }) { MomentViewerHost(model: $0) }
                    .navigationTransition(.zoom(sourceID: pager.start, in: mosaicZoom))
            } else {
                ModelHost({ MomentViewerModel(pager: pager, library: library) }) { MomentViewerHost(model: $0) }
            }
        }
    }
}

extension EnvironmentValues {
    /// The Mosaic's pieces, which a Memory Card opened from them grows out of (U40).
    @Entry var mosaicZoom: Namespace.ID?
}

private struct MomentViewerHost: View {
    @State var model: MomentViewerModel

    var body: some View {
        MomentViewer(model: model)
    }
}

/// The Memory Card everywhere a single moment opens (U20-U25, U42): one card per page on the cream canvas,
/// swiping sideways to the others it was opened among, the neighbours peeking at the edges.
struct MomentViewer: View {
    @Bindable var model: MomentViewerModel
    @Environment(\.camera) private var camera
    @Environment(MoviePreferences.self) private var moviePreferences: MoviePreferences?
    @Environment(AppRouter.self) private var router: AppRouter?
    @Environment(ShrinkRun.self) private var shrinks: ShrinkRun?
    @Environment(PatternLock.self) private var pattern: PatternLock?
    @Environment(\.locksOpen) private var locksOpen
    /// P3.5: Make smaller's sizes for this moment, while the choice is up.
    @State private var shrinking: ShrinkOffer?
    /// P3.6: the moment to move once a folder is picked.
    @State private var movingTo: UUID?
    /// P3.6: why Bring back the original didn't.
    @State private var bringBackFailure: ShrinkRun.BringBack?
    /// M07 while it is open.
    @State private var editing: EditMomentModel?
    /// M15 while it is open, for this moment.
    @State private var deleting: ViewerMoment?
    /// The ••• menu's Add to collection, for this moment.
    @State private var collecting: CollectingMoment?
    /// E01, from Share.
    @State private var exporting: MomentExportModel?
    /// N2: the moment whose two cameras the sheet shows.
    @State private var keepingCamera: KeepingCamera?
    /// P8.11: Share text, a written moment's words.
    @State private var sharingText: SharedText?
    /// The status bar's height and the screen's width: the selfie window is laid out from them, as on the camera.
    @State private var screenWidth: CGFloat = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        GeometryReader { proxy in
            let slot = MemoryCardGeometry.slotWidth(screen: proxy.size.width)
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: MemoryCardGeometry.pageGap) {
                        ForEach(model.ids, id: \.self) { id in
                            page(id)
                                .frame(width: slot, height: proxy.size.height)
                                .task { await model.load(id) }
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, (proxy.size.width - slot) / 2, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne))
                .scrollPosition(id: $model.current)
                .scrollIndicators(.hidden)
                // The opening page is set before the pages are laid out, and the pager stays on the first one while
                // the bar already shows the opened day: once they are laid out (the next turn), go to it.
                .task(id: slot) {
                    await Task.yield()
                    if let id = model.current { reader.scrollTo(id) }
                }
            }
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
        // M05/M06 draw their own bar: back with the day, the time, •••. Swiping back still works.
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .background(SwipeBackEnabler())
        .safeAreaInset(edge: .top, spacing: 0) { topBar.clearOfBareTopEdge() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // Covered: nothing to share, edit or delete until the pattern is drawn.
            if let moment = model.currentMoment, !isCovered(moment) {
                VStack(spacing: 0) {
                    position
                    actions(moment)
                }
            }
        }
        .fullScreenCover(item: $editing) { edit in
            EditMomentView(model: edit) { model.removeFromPager(edit.id) }
        }
        .sheet(item: Binding(get: { deleting.flatMap { $0.isInVault ? nil : $0 } }, set: { deleting = $0 })) { moment in
            DeleteConfirmationSheet(count: 1, parts: moment.parts, movieDrafts: model.movieDrafts(moment.id)) {
                model.delete(moment.id)
            }
        }
        // N27: from the vault, gone for good.
        .confirmationDialog(
            Text("Delete this moment?", bundle: .module),
            isPresented: Binding(get: { deleting?.isInVault == true }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible, presenting: deleting
        ) { moment in
            Button(role: .destructive) { model.delete(moment.id) } label: { Text("Delete", bundle: .module) }
        } message: { _ in
            Text("It's gone for good: the vault keeps nothing in Recently deleted.", bundle: .module, comment: "N27: before deleting a vault moment from its card")
        }
        .confirmationDialog(
            Text("Make this video smaller?", bundle: .module, comment: "Memory Card ••• Make smaller (P3.5): the choice of size"),
            isPresented: Binding { shrinking != nil } set: { if !$0 { shrinking = nil } }, titleVisibility: .visible, presenting: shrinking
        ) { offer in
            ForEach(offer.sizes, id: \.size) { option in
                Button {
                    shrinks?.start(.chosen([offer.id]), size: option.size)
                } label: {
                    Text("\(option.size.label): about \(StorageView.bytes(option.bytes))", bundle: .module, comment: "Memory Card ••• Make smaller (P3.5): a size and what the video takes at it, e.g. Balanced: about 40 MB")
                }
            }
        } message: { offer in
            Text("Now \(StorageView.bytes(offer.bytes)). The original is replaced only after its smaller copy is checked; you can follow it in Settings › Storage.", bundle: .module)
        }
        .sheet(item: $collecting) { collecting in
            CollectionPickerSheet(library: model.library, selection: Binding(
                get: { collecting.selection },
                set: { self.collecting?.selection = $0 }
            ))
            .onDisappear { model.setCollections(self.collecting?.selection ?? collecting.selection, for: collecting.id) }
        }
        .sheet(item: $exporting) { MomentExportSheet(model: $0) }
        .sheet(item: $keepingCamera) { keeping in
            KeepOneCameraSheet(main: model.image(keeping.mainPath), selfie: model.image(keeping.selfiePath)) { camera in
                Task { await model.keepOneCamera(deleting: camera, of: keeping.id) }
            }
        }
        .sheet(item: $sharingText) { ShareSheet(items: [$0.text]).presentationDetents([.medium, .large]) }
        .fileImporter(isPresented: Binding { movingTo != nil } set: { if !$0 { movingTo = nil } }, allowedContentTypes: [.folder]) { result in
            guard let id = movingTo, case let .success(url) = result, let shrinks, (try? shrinks.archive?.setFolder(url)) != nil else { return }
            shrinks.start(.chosen([id]), size: .compact, moving: true)
        }
        .alert(
            Text("Couldn't bring the original back", bundle: .module, comment: "Memory Card ••• Bring back the original (P3.6): it failed"),
            isPresented: Binding { bringBackFailure != nil } set: { if !$0 { bringBackFailure = nil } }, presenting: bringBackFailure
        ) { _ in
            Button(role: .cancel) { bringBackFailure = nil } label: { Text("OK", bundle: .module) }
        } message: { failure in
            switch failure {
            case .busy: Text("A backup, an export or a run in Storage is using the files. Try again when it's done.", bundle: .module)
            case .noFolder, .folderUnavailable: Text("The folder can't be opened. Connect the drive or choose the folder again in Settings › Storage › Move originals.", bundle: .module)
            case .notFound: Text("The folder doesn't have this moment's originals, or they changed there.", bundle: .module)
            case .done, .failed: Text("There may not be enough free space. Free some space and try again.", bundle: .module)
            }
        }
        .alert(
            Text("Couldn't change what you see in memories", bundle: .module),
            isPresented: Binding(get: { model.failedVisibility != nil }, set: { if !$0 { model.dismissVisibilityFailure() } })
        ) {
            Button { model.retryVisibility() } label: { Text("Try again", bundle: .module) }
            Button(role: .cancel) { model.dismissVisibilityFailure() } label: { Text("Dismiss", bundle: .module) }
        }
        .onChange(of: model.ids.isEmpty) { _, isEmpty in if isEmpty { dismiss() } }
        .onChange(of: model.current) { model.stopVoice() }
        .onChange(of: locksOpen, initial: true) { _, open in model.locksOpen = open }
        .onDisappear { model.stopVoice() }
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { _ in
            Task { await model.reload() }
        }
        // Outside the bars' insets: the screen's own.
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { screenWidth = $0 }
    }

    /// N27 PL08: locked, and the pattern not drawn since MimoDays came forward.
    private func isCovered(_ moment: ViewerMoment) -> Bool {
        (moment.isLocked || moment.isLockedWithDay) && !locksOpen
    }

    @ViewBuilder
    private func page(_ id: UUID) -> some View {
        if let moment = model.moments[id], isCovered(moment) {
            LockedMomentPage()
        } else if let moment = model.moments[id] {
            MemoryCardPage(
                model: model, moment: moment, isCurrent: model.current == id, screenWidth: screenWidth,
                edit: { edit(id) }, step: { model.step($0) }
            )
        } else {
            Color.clear
        }
    }

    // MARK: Bar

    /// Back to where the card was opened from (U42).
    private func backLabel(_ moment: ViewerMoment) -> Text {
        switch model.origin {
        case .day: Self.day(moment.captured)
        case .today: Text("Today", bundle: .module)
        // N28: the Mosaic is Memories' timeline now.
        case .mosaic: Text("Memories", bundle: .module)
        case .vault: Text("Vault", bundle: .module)
        case .onThisDay: Text("On this day", bundle: .module)
        case .favorites: Text("Favorites", bundle: .module)
        case .search: Text("Search", bundle: .module)
        case let .collection(title): Text(title)
        case .place: Text("Map", bundle: .module)
        }
    }

    /// From the Map: which of the place's moments this is (U41).
    @ViewBuilder
    private var position: some View {
        if case let .place(name) = model.origin, model.ids.count > 1,
           let index = model.current.flatMap({ model.ids.firstIndex(of: $0) }) {
            Group {
                if let name {
                    Text("\(index + 1) of \(model.ids.count) at \(name)", bundle: .module)
                } else {
                    Text("\(index + 1) of \(model.ids.count)", bundle: .module)
                }
            }
            .textStyle(.noteMeta)
            .foregroundStyle(ColorToken.textSecondary.color)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .accessibilityIdentifier("viewer.position")
        }
    }

    /// `Navigation / Back bar`: ‹ and where it was opened from ("Nov 11", "Map"), its time, the ••• menu.
    private var topBar: some View {
        let ink = ColorToken.textPrimary.color
        return TitleBar {
            Button { dismiss() } label: {
                HStack(spacing: 0) {
                    Icon.glyphBack.image
                        .resizable()
                        .frame(width: 24, height: 24)
                        .foregroundStyle(ink)
                        .flipsForRightToLeftLayoutDirection(true)
                    if let moment = model.currentMoment {
                        backLabel(moment)
                            .textStyle(.editorCancel)
                            .foregroundStyle(ColorToken.textLink.color)
                            .lineLimit(1)
                    }
                }
                .frame(minHeight: Size.minimumTapTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Back", bundle: .module))
            .accessibilityIdentifier("viewer.back")
        } title: {
            if let moment = model.currentMoment {
                Self.time(moment.captured, date: false)
                    .textStyle(.editorTitle)
                    .foregroundStyle(ink)
                    .accessibilityAddTraits(.isHeader)
            }
        } trailing: {
            if let moment = model.currentMoment, !isCovered(moment) {
                Menu {
                    Button { collecting = CollectingMoment(id: moment.id, selection: Set(moment.collections.map(\.id))) } label: {
                        Label { Text("Add to collection", bundle: .module) } icon: { Icon.glyphCollection.image }
                    }
                    NavigationLink(value: MemoriesRoute.day(moment.localDay)) {
                        Label { Text("Show the whole day", bundle: .module) } icon: { Icon.glyphClock.image }
                    }
                    // P8.3: hidden with its day, showing it again is the day's choice (Show the whole day).
                    if !moment.isHiddenWithDay {
                        Button { model.setHidden(!moment.isHidden, moment.id) } label: {
                            Label {
                                if moment.isHidden {
                                    Text("Show in memories", bundle: .module, comment: "Memory Card ••• (P8.3): back into On this day, widgets and automatic movies")
                                } else {
                                    Text("Hide from memories", bundle: .module, comment: "Memory Card ••• (P8.3): out of On this day, widgets and automatic movies; stays in the archive")
                                }
                            } icon: { Icon.glyphArchive.image }
                        }
                        .accessibilityIdentifier("viewer.hideFromMemories")
                    }
                    // N27 PL06: with a pattern only; locked with its day, unlocking it is the day's choice.
                    if pattern?.isSet == true, !moment.isLockedWithDay {
                        Button { model.setLocked(!moment.isLocked, moment.id) } label: {
                            Label {
                                if moment.isLocked {
                                    Text("Unlock this moment", bundle: .module, comment: "Memory Card ••• (N27 PL06)")
                                } else {
                                    Text("Lock this moment", bundle: .module, comment: "Memory Card ••• (N27 PL06): covered everywhere until the pattern is drawn")
                                }
                            } icon: { Icon.glyphLock.image }
                        }
                        .accessibilityIdentifier("viewer.lock")
                    }
                    if pattern?.isSet == true {
                        // Into the vault, the card goes back to where it came from; out of it, it stays.
                        Button {
                            if model.moveToVault(!moment.isInVault, moment.id), !moment.isInVault { dismiss() }
                        } label: {
                            Label {
                                if moment.isInVault {
                                    Text("Move out of the vault", bundle: .module, comment: "Memory Card ••• (N27 PL13): back to Memories, on its own day")
                                } else {
                                    Text("Move to the vault", bundle: .module, comment: "Memory Card ••• (N27 PL06): shows only in the vault")
                                }
                            } icon: { VaultGlyph.image }
                        }
                        .accessibilityIdentifier("viewer.vault")
                    }
                    // P3.5 X07: one moment, from its card.
                    if moment.mediaType == .video, shrinks?.isRunning == false, let offer = ShrinkOffer(moment.id, context: model.library.context) {
                        Button { shrinking = offer } label: {
                            Label { Text("Make smaller", bundle: .module) } icon: { Icon.glyphFilm.image }
                        }
                        .accessibilityIdentifier("viewer.makeSmaller")
                    }
                    // P3.6 X07: one moment's originals to the folder, and back.
                    if moment.mediaType == .video, let shrinks, !shrinks.isRunning, let archive = shrinks.archive {
                        if !archive.moved(moment.id).isEmpty {
                            Button {
                                Task {
                                    let result = await shrinks.bringBack(moment.id)
                                    if result != .done { bringBackFailure = result }
                                }
                            } label: {
                                Label { Text("Bring back the original", bundle: .module) } icon: { Icon.glyphUndo.image }
                            }
                            .accessibilityIdentifier("viewer.bringBack")
                        } else if (try? ShrinkPolicy.candidates(.chosen([moment.id]), size: .compact, in: model.library.context).isEmpty) == false {
                            Button {
                                if archive.hasFolder { shrinks.start(.chosen([moment.id]), size: .compact, moving: true) } else { movingTo = moment.id }
                            } label: {
                                Label { Text("Move original", bundle: .module, comment: "Memory Card ••• (P3.6): the full-size files to the chosen folder, a smaller copy stays") } icon: { Icon.glyphFolder.image }
                            }
                            .accessibilityIdentifier("viewer.moveOriginal")
                        }
                    }
                    // P8.8 GG01: the camera, to take it again; photos and videos.
                    if moment.mediaType != .text {
                        Button { router?.open(.captureAgain(moment.id)) } label: {
                            Label { Text("Capture this again", bundle: .module) } icon: { Icon.glyphCamera.image }
                        }
                        .accessibilityIdentifier("viewer.captureAgain")
                    }
                    if moment.selfiePath != nil, moment.format != .square,
                       let layout = moment.video?.layout ?? moment.photo?.layout {
                        Picker(selection: Binding(
                            get: { layout.isHalves ? PiPLayout.Arrangement.halves : .window },
                            set: { model.setArrangement($0, for: moment.id) }
                        )) {
                            ForEach(PiPLayout.Arrangement.allCases, id: \.self) { $0.label }
                        } label: {
                            Text("Layout", bundle: .module, comment: "Camera and viewer ••• menus (H.8): the selfie in its window, or both cameras in halves")
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("viewer.arrangement")
                    }
                    // N2 DC01: both cameras, out of the vault (the vault keeps nothing in Recently deleted).
                    if moment.selfiePath != nil, !moment.isInVault {
                        Button {
                            keepingCamera = KeepingCamera(id: moment.id, mainPath: moment.mainPath, selfiePath: moment.selfiePath)
                        } label: {
                            Label { Text("Keep one camera…", bundle: .module, comment: "Memory Card ••• (N2 DC01): opens the sheet that deletes the main camera or the selfie") } icon: { Icon.glyphPiP.image }
                        }
                        .accessibilityIdentifier("viewer.keepOneCamera")
                    }
                } label: {
                    Icon.glyphMore.image
                        .resizable()
                        .frame(width: 24, height: 24)
                        .foregroundStyle(ink)
                        .frame(width: Size.minimumTapTarget, height: Size.minimumTapTarget)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text("More", bundle: .module))
                .accessibilityIdentifier("viewer.more")
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(height: 44)
    }

    // MARK: Actions

    /// Share, favourite, edit and delete.
    private func actions(_ moment: ViewerMoment) -> some View {
        let tint = ColorToken.textPrimary.color
        return HStack {
            // E01: as seen or as the camera's files, with what the moment has.
            // P8.11: a written moment shares its words as plain text; no image is made.
            Button {
                if moment.mediaType == .text {
                    sharingText = SharedText(text: TextMoment.shareText(title: moment.title, body: moment.note))
                } else {
                    exporting = MomentExportModel(ids: [moment.id], library: model.library, exactPlace: moviePreferences?.value.exactPlaceInFiles ?? false)
                }
            } label: {
                Icon.glyphShare.image.resizable().frame(width: 24, height: 24).foregroundStyle(tint)
                    .frame(width: Size.minimumTapTarget, height: Size.minimumTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(moment.mediaType == .text ? Text("Share text", bundle: .module) : Text("Share", bundle: .module))
            .accessibilityIdentifier("viewer.share")
            .frame(maxWidth: .infinity)
            Button { model.toggleFavorite(moment.id) } label: {
                (moment.isFavorite ? Icon.glyphHeartFilled : .glyphHeart).image
                    .resizable()
                    .frame(width: 24, height: 24)
                    .foregroundStyle(moment.isFavorite ? ColorToken.actionCoral.color : tint)
                    .frame(width: Size.minimumTapTarget, height: Size.minimumTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.selection, trigger: moment.isFavorite)
            .accessibilityLabel(Text("Favorite", bundle: .module))
            .accessibilityAddTraits(moment.isFavorite ? .isSelected : [])
            .accessibilityIdentifier("viewer.favorite")
            .frame(maxWidth: .infinity)
            Button { edit(moment.id) } label: {
                Icon.glyphNote.image
                    .resizable()
                    .frame(width: 24, height: 24)
                    .foregroundStyle(tint)
                    .frame(width: Size.minimumTapTarget, height: Size.minimumTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Edit", bundle: .module))
            .accessibilityIdentifier("viewer.edit")
            .frame(maxWidth: .infinity)
            Button {
                model.stopVoice()
                deleting = moment
            } label: {
                Icon.glyphTrash.image
                    .resizable()
                    .frame(width: 24, height: 24)
                    .foregroundStyle(tint)
                    .frame(width: Size.minimumTapTarget, height: Size.minimumTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Delete", bundle: .module))
            .accessibilityIdentifier("viewer.delete")
            .frame(maxWidth: .infinity)
        }
        .padding(.top, 6)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity)
        .background {
            ColorToken.canvas.color
                .overlay(alignment: .top) {
                    Rectangle().fill(ColorToken.textPrimary.color.opacity(0.14)).frame(height: 0.6)
                }
                .ignoresSafeArea()
        }
    }

    private func edit(_ id: UUID) {
        model.stopVoice()
        let services = camera ?? .simulated
        editing = EditMomentModel(id: id, library: model.library, voice: services.voice, places: services.places)
    }

    // MARK: Pieces

    /// "Nov 11", in the moment's own time zone.
    static func day(_ captured: CaptureTime) -> Text {
        var format = Date.FormatStyle().month(.abbreviated).day()
        format.timeZone = captured.timeZone
        return Text(captured.instant, format: format)
    }

    /// "6:42 PM", or "Wed, Nov 11, 2026 · 6:42 PM", in the moment's own time zone.
    static func time(_ captured: CaptureTime, date: Bool) -> Text {
        var clock = Date.FormatStyle(date: .omitted, time: .shortened)
        clock.timeZone = captured.timeZone
        guard date else { return Text(captured.instant, format: clock) }
        var day = Date.FormatStyle().weekday(.abbreviated).month(.abbreviated).day().year()
        day.timeZone = captured.timeZone
        return Text("Day and time: \(Text(captured.instant, format: day)) · \(Text(captured.instant, format: clock))", bundle: .module)
    }
}

/// `Viewer / Voice pill`: play or stop, its length and its waveform, filling coral as it plays.
/// On the canvas a cream hand-cut card; on a video a translucent cream capsule without the waveform.
struct VoicePill: View {
    let model: MomentViewerModel
    let id: UUID
    let voice: ViewerMoment.Voice
    let onPhoto: Bool

    var body: some View {
        let isPlaying = model.playingVoice == id
        let progress = isPlaying && voice.duration > 0 ? min(model.voiceTime / voice.duration, 1) : 0
        let length = Text(Duration.seconds(voice.duration.rounded()), format: .time(pattern: .minuteSecond))
        Button { model.toggleVoice(id) } label: {
            Group {
                if onPhoto {
                    HStack(spacing: 8) {
                        (isPlaying ? Icon.glyphPause : .glyphPlay).image.resizable().scaledToFit().frame(width: 20, height: 20)
                        Text("Voice note · \(length)", bundle: .module).textStyle(.voicePill)
                    }
                    .foregroundStyle(ColorToken.mediaFrame.color)
                    .padding(.leading, 12)
                    .padding(.trailing, 20)
                    .frame(minWidth: 230, minHeight: 40, alignment: .leading)
                    .background(Capsule().fill(ColorToken.mediaFrame.color.opacity(0.18)))
                } else {
                    HStack(spacing: 12) {
                        (isPlaying ? Icon.glyphPause : .glyphPlay).image
                            .resizable()
                            .scaledToFit()
                            .frame(width: 20, height: 20)
                            .foregroundStyle(ColorToken.textOnCoral.color)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(ColorToken.actionCoral.color))
                        Text("Voice note · \(length)", bundle: .module)
                            .textStyle(.voicePill)
                            .foregroundStyle(ColorToken.textPrimary.color)
                        Spacer(minLength: 8)
                        WaveformBars(
                            levels: model.voiceLevels[id] ?? [], count: MomentViewerModel.voiceBars,
                            filled: Int((progress * Double(MomentViewerModel.voiceBars)).rounded()),
                            minHeight: 8, maxHeight: 22, rest: ColorToken.textPrimary.color.opacity(0.55)
                        )
                        .frame(width: CGFloat(MomentViewerModel.voiceBars) * 6, height: 24)
                        .environment(\.layoutDirection, .leftToRight)
                        .accessibilityHidden(true)
                    }
                    .padding(.leading, 10)
                    .padding(.trailing, 26)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                    .background(FieldBlob().fill(ColorToken.surfaceCard.color).shadow(color: Color(hex: 0x4B2938).opacity(0.08), radius: 2, y: 1))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Voice note · \(length)", bundle: .module))
        .accessibilityInputLabels([Text("Voice note", bundle: .module)])
        .accessibilityValue(isPlaying ? Text(Duration.seconds(model.voiceTime.rounded()), format: .time(pattern: .minuteSecond)) : Text(verbatim: ""))
        .accessibilityHint(Text(isPlaying ? "Stops it" : "Plays it", bundle: .module))
        .accessibilityIdentifier("viewer.voice")
    }
}

/// The ••• menu's Add to collection: the moment and the collections ticked so far.
struct CollectingMoment: Identifiable {
    let id: UUID
    var selection: Set<UUID>
}

/// P8.11: words for the share sheet.
struct SharedText: Identifiable {
    let id = UUID()
    let text: String
}

/// The system share sheet for files. Its Save Image / Save Video would raise the Photos prompt without our
/// explainer, so it's offered only once Photos is allowed; until then our own Save to Photos asks first.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context _: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if !PermissionStatus(PHPhotoLibrary.authorizationStatus(for: .addOnly)).isUsable {
            controller.excludedActivityTypes = [.saveToCameraRoll]
        }
        return controller
    }

    func updateUIViewController(_: UIActivityViewController, context _: Context) {}
}

/// Keeps the edge swipe back on screens that hide the navigation bar to draw their own (M05/M06).
struct SwipeBackEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context _: Context) -> Controller { Controller() }
    func updateUIViewController(_: Controller, context _: Context) {}

    final class Controller: UIViewController {
        private weak var previous: (any UIGestureRecognizerDelegate)?
        private weak var navigation: UINavigationController?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let navigation = navigationController, navigation.viewControllers.count > 1,
                  let gesture = navigation.interactivePopGestureRecognizer else { return }
            self.navigation = navigation
            previous = gesture.delegate
            gesture.isEnabled = true
            gesture.delegate = nil
        }

        // Back as it was before the screen goes: a nil delegate on the root screen can freeze the swipe.
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            navigation?.interactivePopGestureRecognizer?.delegate = previous
        }
    }
}

/// N2: what the Keep one camera sheet shows.
struct KeepingCamera: Identifiable {
    let id: UUID
    let mainPath: String?
    let selfiePath: String?
}
