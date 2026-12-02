import AVFoundation
import Core
import DesignSystem
import Persistence
import Photos
import SwiftData
import SwiftUI

struct MovieExportScreen: View {
    let projectID: UUID
    @Environment(\.mediaLibrary) private var library
    @Environment(MoviePreferences.self) private var moviePreferences: MoviePreferences?
    @Environment(MovieExportCenter.self) private var exports: MovieExportCenter?

    var body: some View {
        if let library, let project = MovieStore.project(projectID, in: library.context) {
            // P8.13: the export under way for this movie, kept by the center while its screen is closed.
            ModelHost({ ExportSlot(model: slot(project, library: library)) }) { slot in
                if let model = slot.model {
                    ModelHost({ MemoriesModel(context: library.context, store: library.store, thumbnails: library.thumbnails) }) { tiles in
                        MovieExportHost(model: model, tiles: tiles)
                    }
                    .onDisappear { exports?.release(model) }
                } else if let other = exports?.active {
                    MovieExportElsewhere(title: other.project.title, projectID: other.project.id)
                }
            }
        }
    }

    private func slot(_ project: MovieProject, library: MediaLibrary) -> MovieExportModel? {
        let make = {
            MovieExportModel(
                project: project, library: library, defaults: moviePreferences?.value ?? MovieDefaults(), continuation: exports?.continuation
            )
        }
        guard let exports else { return make() }
        return exports.model(for: project, make: make)
    }
}

/// The model for one visit to the export screen, or none while another movie exports.
private final class ExportSlot {
    let model: MovieExportModel?
    init(model: MovieExportModel?) { self.model = model }
}

/// P8.13: one export at a time. Export on a second movie while the first is made offers View export for it.
private struct MovieExportElsewhere: View {
    let title: String
    let projectID: UUID
    @Environment(AppRouter.self) private var router

    var body: some View {
        VStack(spacing: 0) {
            BackTitleBar(back: Text("Edit", bundle: .module), title: Text("Export movie", bundle: .module)) { pop() }
            Spacer()
            Text("“\(title)” is being exported. One movie is made at a time.", bundle: .module, comment: "P8.13: Export tapped on a second movie while another one is exported")
                .textStyle(.sheetBody)
                .foregroundStyle(ColorToken.textBody.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 40)
            Spacer()
            Button {
                pop()
                router.moviesPath.append(.export(projectID))
            } label: { Text("View export", bundle: .module) }
                .buttonStyle(.primary)
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
                .accessibilityIdentifier("export.viewOther")
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
    }

    private func pop() {
        if !router.moviesPath.isEmpty { router.moviesPath.removeLast() }
    }
}

private struct MovieExportHost: View {
    @State var model: MovieExportModel
    @State var tiles: MemoriesModel
    var body: some View { MovieExportView(model: model, tiles: tiles) }
}

/// F11 options, then F12 rendering, F13 ready or F14 failed, all on one pushed screen.
struct MovieExportView: View {
    let model: MovieExportModel
    let tiles: MemoriesModel
    @Environment(AppRouter.self) private var router
    @Environment(\.mediaLibrary) private var library
    @Environment(\.celebrations) private var celebrations
    /// N17 CC02: the first movie, the first year movie.
    @State private var celebrating: Celebration?

    var body: some View {
        Group {
            switch model.phase {
            case .options: MovieExportOptions(model: model, cover: cover)
            case .waiting:
                MovieRendering(progress: nil, remaining: nil, cover: cover, away: away, cancel: model.cancel, back: backToMovies)
            case let .rendering(progress, remaining):
                MovieRendering(progress: progress, remaining: remaining, cover: cover, away: away, cancel: model.cancel, back: backToMovies)
            case .canceled:
                MovieExportEnded(canceled: true, again: model.start, back: backToMovies)
            case .stopped:
                MovieExportEnded(canceled: false, again: model.start, back: backToMovies)
            case let .ready(render):
                MovieReady(title: model.project.title, render: render, url: library.flatMap { try? $0.store.url(for: render.relativePath) }, cover: cover) {
                    router.moviesPath = []
                }
                .task { await celebrateMovie() }
            case let .failed(failure):
                MovieExportFailed(model: model, failure: failure) {
                    if !router.moviesPath.isEmpty { router.moviesPath.removeLast() }
                }
            }
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
        .overlay {
            if let celebrating { CelebrationOverlay(celebration: celebrating) { self.celebrating = nil } }
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .task(id: coverID) { if let id = coverID { await tiles.load(id) } }
        // P8.20: the movie is watched being made; where iOS can't carry it on, locking would stop it.
        .keepsScreenOn({
            switch model.phase {
            case .waiting, .rendering: true
            default: false
            }
        }())
    }

    /// N17 CC02: over Export ready, a moment after it shows.
    private func celebrateMovie() async {
        guard let celebrations, let context = library?.context else { return }
        let counts = Celebration.Counts(movies: context)
        let now = Date.now, calendar = Calendar.current
        guard let celebration = celebrations.due(among: Celebration.movies, counts, now: now, calendar: calendar) else { return }
        try? await Task.sleep(for: .seconds(0.4))
        guard !Task.isCancelled, celebrations.claim(celebration, among: Celebration.movies, counts, now: now, calendar: calendar) else { return }
        celebrating = celebration
    }

    /// P8.13 F12: what the screen says about leaving MimoDays.
    private var away: MovieRendering.Away {
        if model.runsInBackground { return .iOS }
        if model.foregroundOnly { return .stayOpen }
        return .minutes
    }

    /// JJ02: the export goes on; Movies shows it with View export.
    private func backToMovies() {
        router.moviesPath = []
    }

    /// The movie's first moment, past any text card (it has no picture), and of the ones the render kept.
    private var coverID: UUID? {
        model.plan.clips.first { if case .card = $0.media { false } else { true } }?.momentID
    }
    private var cover: UIImage? { coverID.flatMap { tiles.images[$0] } }
}

// MARK: - F11

struct MovieExportOptions: View {
    @Bindable var model: MovieExportModel
    let cover: UIImage?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            BackTitleBar(back: Text("Edit", bundle: .module), title: Text("Export movie", bundle: .module)) { dismiss() }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .center, spacing: 21) {
                        Poster(image: cover)
                            .frame(width: 60, height: 104)
                            .clipShape(MoviePosterBlob())
                            .overlay(MoviePosterBlob().stroke(ColorToken.mediaFrame.color, lineWidth: 6).clipShape(MoviePosterBlob()))
                            .shadow(color: Color(hex: 0x4B2938).opacity(0.15), radius: 4, y: 2)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(model.project.title)
                                .textStyle(TextStyle(.heading, size: 24, weight: 600, relativeTo: .title2, maximumScale: 1.35))
                                .foregroundStyle(ColorToken.textPrimary.color)
                            Text(MovieCard.length(model.plan.duration, model.project.aspectRatio, clips: model.plan.clips.count))
                                .textStyle(.noteMeta)
                                .foregroundStyle(ColorToken.textSecondary.color)
                        }
                    }
                    .padding(.leading, 15)
                    .padding(.top, 9)
                    caps(Text("Quality", bundle: .module)).padding(.top, 25)
                    SegmentedControl(selection: $model.resolution, options: MovieResolution.allCases, labelSize: 15) { $0.title }
                        .padding(.horizontal, 20)
                        .padding(.top, 6)
                        .accessibilityIdentifier("export.quality")
                    note(sizeNote).padding(.top, 8)
                    caps(Text("Privacy", bundle: .module)).padding(.top, 19)
                    VStack(spacing: 0) {
                        toggle(Text("Date in the file", bundle: .module), isOn: $model.dateInFile, id: "export.date")
                        Color(hex: 0x4B2938).opacity(0.12).frame(height: 1).padding(.leading, 16)
                        toggle(Text("Exact place in the file", bundle: .module), isOn: $model.placeInFile, id: "export.place")
                    }
                    .background(ColorToken.surfaceCard.color, in: HandCutCard())
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    note(Text("Captions you added are part of the picture. File details are hidden unless you turn them on.", bundle: .module))
                        .padding(.top, 12)
                }
                .padding(.bottom, 24)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            if model.canLeave {
                // JJ01, only when iOS can take the export on.
                Text("You can leave MimoDays while the movie is being made.", bundle: .module, comment: "P8.13 F11: above Export movie when iOS 26 can continue the export in the background")
                    .textStyle(.meta)
                    .foregroundStyle(ColorToken.textBody.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.bottom, 14)
            }
            Button(action: model.start) { Text("Export movie", bundle: .module) }
                .buttonStyle(.primary)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
                .accessibilityIdentifier("export.start")
        }
    }

    /// "About 95 MB. You have 12 GB free."
    private var sizeNote: Text {
        let size = model.estimatedBytes(model.resolution).formatted(.byteCount(style: .file).locale(AppLanguage.shared.locale))
        if let free = model.available {
            return Text("About \(size). You have \(free.formatted(.byteCount(style: .file).locale(AppLanguage.shared.locale))) free.", bundle: .module)
        }
        return Text("About \(size).", bundle: .module)
    }

    private func caps(_ text: Text) -> some View {
        text.textStyle(.labelCaps).foregroundStyle(ColorToken.textSecondary.color).padding(.horizontal, 22).accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: Text) -> some View {
        text.textStyle(.meta).foregroundStyle(ColorToken.textSecondary.color).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 22)
    }

    private func toggle(_ title: Text, isOn: Binding<Bool>, id: String) -> some View {
        Toggle(isOn: isOn) { title.textStyle(.rowTitle).foregroundStyle(ColorToken.textPrimary.color) }
            .tint(ColorToken.actionCoral.color)
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
            .accessibilityIdentifier(id)
    }
}

extension MovieResolution {
    var title: Text {
        switch self {
        case .p720: Text(verbatim: "720p")
        case .p1080: Text(verbatim: "1080p")
        case .p2160: Text("4K", bundle: .module, comment: "Movie export quality, 2160p")
        }
    }
}

extension MovieCard {
    /// "1:04 · 9:16 · 24 clips".
    static func length(_ seconds: Double, _ shape: MovieAspectRatio, clips: Int) -> String {
        let length = Duration.seconds(seconds.rounded()).formatted(.time(pattern: .minuteSecond).locale(AppLanguage.shared.locale))
        return String(appLocalized: "\(length) · \(shape.label) · \(clips) clips", bundle: .module, comment: "F11: the movie's length, shape and clip count")
    }
}

/// `Navigation / Back bar` with a back word and a centred title.
struct BackTitleBar: View {
    let back: Text
    var title: Text?
    let action: () -> Void

    var body: some View {
        TitleBar {
            Button(action: action) {
                HStack(spacing: 0) {
                    Icon.glyphBack.image
                        .resizable()
                        .frame(width: 24, height: 24)
                        .foregroundStyle(ColorToken.textPrimary.color)
                        .flipsForRightToLeftLayoutDirection(true)
                    back.textStyle(.editorCancel).foregroundStyle(ColorToken.textLink.color)
                }
                .padding(.leading, 8)
                .padding(.trailing, 12)
                .frame(minHeight: Size.minimumTapTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("back")
        } title: {
            if let title {
                title
                    .textStyle(.editorTitle)
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .frame(height: 44)
    }
}

/// The movie's first picture, or its placeholder brown.
struct Poster: View {
    let image: UIImage?

    var body: some View {
        LinearGradient(colors: [Color(hex: 0xA58C7C), Color(hex: 0x7E6659)], startPoint: .top, endPoint: .bottom)
            .overlay { if let image { Image(uiImage: image).filling() } }
    }
}

/// `Movie / Poster` on F12/F13: 160×284, a 5 pt cream frame, tilted.
private struct TiltedPoster: View {
    let image: UIImage?
    let degrees: Double

    var body: some View {
        Poster(image: image)
            .frame(width: 160, height: 284)
            .clipShape(MoviePosterBlob())
            .overlay(MoviePosterBlob().stroke(ColorToken.mediaFrame.color, lineWidth: 10).clipShape(MoviePosterBlob()))
            .shadow(color: Color(hex: 0x4B2938).opacity(0.18), radius: 8, y: 4)
            .rotationEffect(.degrees(degrees))
            .accessibilityHidden(true)
    }
}

// MARK: - F12

struct MovieRendering: View {
    /// What leaving MimoDays does to the export.
    enum Away {
        /// iOS 26 took it on: it goes on, with the system's progress (JJ02).
        case iOS
        /// iOS turned it down: MimoDays has to stay open.
        case stayOpen
        /// Before iOS 26: a few minutes in the background, then a notice when ready.
        case minutes
    }

    /// Nil while it waits its turn with iOS.
    let progress: Double?
    let remaining: Double?
    let cover: UIImage?
    var away = Away.minutes
    let cancel: () -> Void
    var back: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    TiltedPoster(image: cover, degrees: -2).padding(.top, 93)
                    Text("Making your movie", bundle: .module)
                        .textStyle(TextStyle(.heading, size: 26, weight: 600, relativeTo: .title1, maximumScale: 1.35))
                        .foregroundStyle(ColorToken.textPrimary.color)
                        .multilineTextAlignment(.center)
                        .padding(.top, 37)
                        .accessibilityAddTraits(.isHeader)
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color(hex: 0xE0D2C6))
                            Capsule().fill(ColorToken.actionCoral.color).frame(width: proxy.size.width * min(max(progress ?? 0, 0), 1))
                        }
                    }
                    .frame(height: 8)
                    .padding(.horizontal, 40)
                    .padding(.top, 22)
                    .accessibilityElement()
                    .accessibilityLabel(Text("Progress", bundle: .module))
                    .accessibilityValue(status)
                    .accessibilityIdentifier("export.progress")
                    status
                        .textStyle(.noteMeta)
                        .foregroundStyle(ColorToken.textLink.color)
                        .padding(.top, 16)
                    note
                        .textStyle(.sheetBody)
                        .foregroundStyle(ColorToken.textBody.color)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 48)
                        .padding(.top, 24)
                }
                .frame(maxWidth: .infinity)
            }
            if away == .iOS {
                Button(action: back) { Text("Back to Movies", bundle: .module, comment: "P8.13 F12 and JJ05: closes the export screen; the export goes on in the background") }
                    .buttonStyle(.primary)
                    .padding(.horizontal, 20)
                    .accessibilityIdentifier("export.backToMovies")
            }
            Button(action: cancel) { Text("Cancel export", bundle: .module, comment: "P8.13 F12: stops the export, the draft stays") }
                .buttonStyle(TextButtonStyle())
                .padding(.horizontal, 20)
                .padding(.top, away == .iOS ? 6 : 0)
                .padding(.bottom, 16)
                .accessibilityIdentifier("export.cancel")
        }
    }

    private var note: Text {
        switch away {
        case .iOS: Text("You can leave MimoDays. The export goes on, and its progress shows on the Lock Screen.", bundle: .module, comment: "P8.13 JJ02: iOS 26 continues the export in the background")
        case .stayOpen: Text("Keep MimoDays open to finish this export.", bundle: .module, comment: "P8.13 F12: iOS couldn't take the export on")
        case .minutes: Text("You can leave this screen or lock the phone. We'll let you know when it's ready.", bundle: .module)
        }
    }

    /// "42% · about 20 seconds left", or "Waiting to export…".
    private var status: Text {
        guard let progress else {
            return Text("Waiting to export…", bundle: .module, comment: "P8.13 F12: iOS has the export queued behind other work")
        }
        let percent = progress.formatted(.percent.precision(.fractionLength(0)).locale(AppLanguage.shared.locale))
        guard let remaining else { return Text(percent) }
        let left = Duration.seconds(max(remaining.rounded(), 1)).formatted(.units(allowed: [.minutes, .seconds], width: .wide, maximumUnitCount: 1).locale(AppLanguage.shared.locale))
        return Text("\(percent) · about \(left) left", bundle: .module, comment: "F12: progress and time left, as 42% · about 20 seconds left")
    }
}

// MARK: - F13

struct MovieReady: View {
    let title: String
    let render: MovieRender
    let url: URL?
    let cover: UIImage?
    let done: () -> Void
    @State private var watching = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    Button { watching = true } label: {
                        TiltedPoster(image: cover, degrees: 2)
                            .overlay { PlayDisc() }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Play the movie", bundle: .module))
                    .accessibilityIdentifier("ready.play")
                    .overlay(alignment: .topTrailing) {
                        Icon.markStarSmall.image.resizable().frame(width: 17.2, height: 17.5)
                            .foregroundStyle(ColorToken.accentCoralMark.color).offset(x: 41, y: -5).accessibilityHidden(true)
                    }
                    .overlay(alignment: .bottomLeading) {
                        Icon.markStarSolo.image.resizable().frame(width: 39.2, height: 40.4)
                            .foregroundStyle(ColorToken.accentApricot.color).offset(x: -32, y: -10).accessibilityHidden(true)
                    }
                    .padding(.top, 43)
                    Text("Your movie is ready", bundle: .module)
                        .textStyle(TextStyle(.heading, size: 28, weight: 600, relativeTo: .title1, maximumScale: 1.35))
                        .foregroundStyle(ColorToken.textPrimary.color)
                        .multilineTextAlignment(.center)
                        .padding(.top, 36)
                        .accessibilityAddTraits(.isHeader)
                    Text(meta)
                        .textStyle(.noteMeta)
                        .foregroundStyle(ColorToken.textSecondary.color)
                        .padding(.top, 8)
                        .padding(.bottom, 48)
                }
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            MovieFileButtons(url: url, primary: .photos)
                .padding(.horizontal, 20)
            Button(action: done) { Text("Done", bundle: .module) }
                .buttonStyle(TextButtonStyle())
                .padding(.top, 18)
                .accessibilityIdentifier("ready.done")
            MadeWithLine()
                .padding(.horizontal, 20)
                .padding(.top, 6)
                .padding(.bottom, 12)
        }
        .background(alignment: .top) {
            // `Hero / Bg`: the sage card runs off the top of the screen, 460×580 from 60 pt above it.
            DayCardBlob()
                .fill(ColorToken.accentMint.color)
                .frame(width: 460, height: 580)
                .offset(y: -60)
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
        .fullScreenCover(isPresented: $watching) {
            if let url { RenderedMoviePlayer(url: url) }
        }
    }

    /// "October 2026 · 1:04 · 95 MB".
    private var meta: String {
        let length = Duration.seconds(render.duration.rounded()).formatted(.time(pattern: .minuteSecond).locale(AppLanguage.shared.locale))
        return "\(title) · \(length) · \(render.byteCount.formatted(.byteCount(style: .file).locale(AppLanguage.shared.locale)))"
    }
}

/// `Media / Play button`: a 64 pt cream disc with the plum play glyph.
struct PlayDisc: View {
    var body: some View {
        Icon.glyphPlay.image
            .resizable()
            .frame(width: 30, height: 30)
            .foregroundStyle(ColorToken.textPrimary.color)
            .offset(x: 2)
            .frame(width: 64, height: 64)
            .background(Circle().fill(ColorToken.mediaFrame.color.opacity(0.9)))
            .shadow(color: Color(hex: 0x4B2938).opacity(0.15), radius: 6, y: 3)
            .accessibilityHidden(true)
    }
}

/// Save to Photos, Share, Save to Files for a rendered file (F13; F15 shows the first two side by side).
struct MovieFileButtons: View {
    enum Primary { case photos }
    let url: URL?
    let primary: Primary
    @State private var saved = false
    @State private var problem: PhotosSaveProblem?
    @State private var exporting = false
    @State private var sharing = false
    @State private var savingToPhotos = false
    @State private var asker = PermissionAsker()
    @Environment(\.permissions) private var permissions

    var body: some View {
        VStack(spacing: 12) {
            Button { Task { await saveToPhotos() } } label: {
                HStack(spacing: 8) {
                    (saved ? Icon.glyphCheck : Icon.glyphDownload).image.resizable().frame(width: 20, height: 20)
                    saved ? Text("Saved to Photos", bundle: .module) : Text("Save to Photos", bundle: .module)
                }
            }
            .buttonStyle(.primary)
            .disabled(url == nil || saved)
            .accessibilityIdentifier("ready.photos")
            if url != nil {
                Button { sharing = true } label: {
                    Label { Text("Share", bundle: .module) } icon: { Icon.glyphShare.image.resizable().frame(width: 20, height: 20) }
                }
                .buttonStyle(SecondaryButtonStyle())
                // The Photos explainer may be up: one sheet at a time.
                .disabled(savingToPhotos)
                .accessibilityIdentifier("ready.share")
            }
            Button { exporting = true } label: {
                Label { Text("Save to Files", bundle: .module) } icon: { Icon.glyphFolder.image.resizable().frame(width: 20, height: 20) }
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(url == nil || savingToPhotos)
            .accessibilityIdentifier("ready.files")
        }
        .sheet(isPresented: $exporting) {
            if let url { FileExportSheet(url: url).ignoresSafeArea() }
        }
        .sheet(isPresented: $sharing) {
            if let url { ShareSheet(items: [url]) }
        }
        .permissionExplainers(asker)
        .photosSaveAlert($problem)
    }

    private func saveToPhotos() async {
        // Taken before the first wait: a second tap doesn't save the movie twice.
        guard let url, !savingToPhotos else { return }
        savingToPhotos = true
        defer { savingToPhotos = false }
        // Our explainer closed without Continue: nothing is asked or saved.
        guard await asker.request(.photoLibrary, using: permissions) != .notDetermined else { return }
        do {
            try await MovieFiles.saveToPhotos(url)
            saved = true
        } catch MovieFiles.Failure.notAllowed {
            problem = .notAllowed
        } catch {
            problem = .other
        }
    }
}

/// Why Save to Photos failed: only a refusal can be undone, in iOS Settings.
enum PhotosSaveProblem {
    case notAllowed
    case other
}

extension View {
    /// "Couldn't save to Photos", with a way to iOS Settings when adding to Photos isn't allowed.
    func photosSaveAlert(_ problem: Binding<PhotosSaveProblem?>) -> some View {
        modifier(PhotosSaveAlert(problem: problem))
    }
}

private struct PhotosSaveAlert: ViewModifier {
    @Binding var problem: PhotosSaveProblem?
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content.alert(Text("Couldn't save to Photos", bundle: .module), isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } }), presenting: problem) { problem in
            if problem == .notAllowed {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: { Text("Open iOS Settings", bundle: .module) }
            }
            Button(role: .cancel) {} label: { Text("OK", bundle: .module) }
        } message: { problem in
            switch problem {
            case .notAllowed: Text("Allow MimoDays to add to your photos in iOS Settings.", bundle: .module)
            case .other: Text("Something went wrong. Try again.", bundle: .module)
            }
        }
    }
}

enum MovieFiles {
    enum Failure: Error { case notAllowed }

    /// The shape a rendered file really has: the draft's can have changed since it was made (rev-library).
    static func shape(of url: URL) async -> MovieAspectRatio? {
        guard let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
              let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) else { return nil }
        let upright = size.applying(transform)
        guard upright.height != 0 else { return nil }
        let aspect = abs(upright.width / upright.height)
        return MovieAspectRatio.allCases.min {
            let a = $0.renderSize(.p1080), b = $1.renderSize(.p1080)
            return abs(a.width / a.height - aspect) < abs(b.width / b.height - aspect)
        }
    }

    static func saveToPhotos(_ url: URL) async throws {
        try await saveToPhotos([url])
    }

    /// Each photo or video as its own item in Photos.
    /// Never asks by itself: callers show our explainer first (`PermissionAsker`).
    static func saveToPhotos(_ urls: [URL]) async throws {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        guard status == .authorized || status == .limited else { throw Failure.notAllowed }
        try await PHPhotoLibrary.shared().performChanges {
            for url in urls {
                let isVideo = ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased())
                PHAssetCreationRequest.forAsset().addResource(with: isVideo ? .video : .photo, fileURL: url, options: nil)
            }
        }
    }
}

/// `Button / Secondary`: a 20 pt glyph and body-face words on the hand-cut chip shape, 48 pt tall.
struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(SecondaryLabelStyle())
            .textStyle(TextStyle(.body, size: 15, weight: 700, relativeTo: .subheadline, maximumScale: 1.35))
            .foregroundStyle(ColorToken.textPrimary.color)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background { ColorToken.surfaceChip.color.mask { Icon.shapeButton.image.resizable() } }
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
            .contentShape(Rectangle())
    }
}

private struct SecondaryLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon
            configuration.title
        }
    }
}

/// Files' own picker, saving a copy of the movie where the person chooses.
struct FileExportSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context _: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: [url], asCopy: true)
    }

    func updateUIViewController(_: UIDocumentPickerViewController, context _: Context) {}
}

/// A rendered movie, played on F10's frame with only ×.
struct RenderedMoviePlayer: View {
    let url: URL
    @State private var player: AVPlayer?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let player {
                MovieWatchView(player: player, close: { dismiss() }) { EmptyView() }
            } else {
                Color(hex: 0x2A1B21).ignoresSafeArea()
            }
        }
        .onAppear {
            let player = AVPlayer(url: url)
            self.player = player
            player.play()
        }
        .onDisappear { player?.pause() }
    }
}

// MARK: - F14

/// P8.13 JJ05: Cancel export tapped, or iOS stopped it. The draft is as it was either way.
struct MovieExportEnded: View {
    let canceled: Bool
    let again: () -> Void
    let back: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    ExplainerArt(glyph: .explainerWarning, ink: .textLink).padding(.top, 116)
                    Group {
                        if canceled {
                            Text("Export canceled", bundle: .module, comment: "P8.13 JJ05: after Cancel export")
                        } else {
                            Text("Export stopped", bundle: .module, comment: "P8.13 JJ05: iOS stopped the export (the system's Cancel, low battery, time ran out)")
                        }
                    }
                    .textStyle(TextStyle(.heading, size: 26, weight: 600, relativeTo: .title1, maximumScale: 1.35))
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .multilineTextAlignment(.center)
                    .padding(.top, 16)
                    .accessibilityAddTraits(.isHeader)
                    Group {
                        if canceled {
                            Text("You stopped it. The draft is unchanged.", bundle: .module, comment: "P8.13 JJ05: under Export canceled")
                        } else {
                            Text("Your draft is safe.", bundle: .module, comment: "P8.13 JJ05: under Export stopped")
                        }
                    }
                    .textStyle(.sheetBody)
                    .foregroundStyle(ColorToken.textBody.color)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 40)
                    .padding(.top, 14)
                }
                .frame(maxWidth: .infinity)
            }
            Button(action: again) {
                if canceled {
                    Text("Export again", bundle: .module, comment: "P8.13 JJ05: starts the canceled export again with the same options")
                } else {
                    Text("Try again", bundle: .module)
                }
            }
            .buttonStyle(.primary)
            .padding(.horizontal, 20)
            .accessibilityIdentifier("export.again")
            Button(action: back) { Text("Back to Movies", bundle: .module) }
                .buttonStyle(TextButtonStyle())
                .padding(.top, 14)
                .padding(.bottom, 32)
                .accessibilityIdentifier("export.backToMovies")
        }
    }
}

struct MovieExportFailed: View {
    let model: MovieExportModel
    let failure: MovieExportModel.Failure
    let backToEditor: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    ExplainerArt(glyph: .explainerWarning, ink: .textLink).padding(.top, 116)
                    Text("The movie couldn't be finished", bundle: .module)
                        .textStyle(TextStyle(.heading, size: 26, weight: 600, relativeTo: .title1, maximumScale: 1.35))
                        .foregroundStyle(ColorToken.textPrimary.color)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 260)
                        .padding(.top, 16)
                        .accessibilityAddTraits(.isHeader)
                    body(for: failure)
                        .textStyle(.sheetBody)
                        .foregroundStyle(ColorToken.textBody.color)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 40)
                        .padding(.top, 14)
                }
                .frame(maxWidth: .infinity)
            }
            VStack(spacing: 12) {
                switch failure {
                case .space:
                    if model.resolution != .p720 {
                        Button(action: model.retryAt720) {
                            Text("Make it in 720p (about \(model.estimatedBytes(.p720).formatted(.byteCount(style: .file).locale(AppLanguage.shared.locale))))", bundle: .module)
                        }
                        .buttonStyle(.primary)
                        .accessibilityIdentifier("failed.smaller")
                    }
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    } label: { Text("Free up space", bundle: .module) }
                        .buttonStyle(SecondaryButtonStyle())
                        .accessibilityIdentifier("failed.space")
                case .other:
                    Button(action: model.start) { Text("Try again", bundle: .module) }
                        .buttonStyle(.primary)
                        .accessibilityIdentifier("failed.retry")
                }
            }
            .padding(.horizontal, 20)
            Button(action: backToEditor) { Text("Back to the editor", bundle: .module) }
                .buttonStyle(TextButtonStyle())
                .padding(.top, 14)
                .padding(.bottom, 32)
                .accessibilityIdentifier("failed.back")
        }
    }

    private func body(for failure: MovieExportModel.Failure) -> Text {
        switch failure {
        case let .space(needed):
            Text("There isn't enough free space on this iPhone.\nIt needs about \(needed.formatted(.byteCount(style: .file).locale(AppLanguage.shared.locale))) more.\nYour draft is safe.", bundle: .module)
        case .other:
            Text("Something went wrong while making it.\nYour draft is safe.", bundle: .module)
        }
    }
}
