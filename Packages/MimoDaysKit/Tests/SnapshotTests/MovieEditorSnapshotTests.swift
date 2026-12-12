@testable import AppFeature
@testable import Core
import DesignSystem
import CoreImage
import Foundation
import Persistence
import SwiftData
import SwiftUI
import Testing
import TestSupport

/// The movie editor F06-F09 and U50-U54 (the stage's player doesn't draw offscreen), the export F11-F14 and the movie page F15.
@MainActor
@Suite(.tags(.snapshot))
struct MovieEditorSnapshotTests {
    private let container = try! TestStore.container()
    private let store: MediaStore
    private static var stores: [ModelContainer] = []

    init() throws {
        store = try MediaStore(root: FileManager.default.temporaryDirectory.appending(path: "MovieEditorSnapshots-\(UUID().uuidString)"))
        Self.stores.append(container)
    }

    private var context: ModelContext { container.mainContext }
    private var library: MediaLibrary { MediaLibrary(context: context, store: store, thumbnails: ThumbnailPipeline()) }

    /// October 2026: `count` moments a day apart from Wed, Oct 7, at Oakland; `voice` of them with a voice note.
    private func project(_ count: Int = 8) async throws -> MovieProject {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        let saver = MomentSaver(context: context, store: store, clock: TestDateProvider(), freeBytes: { nil })
        var ids: [UUID] = []
        for index in 0..<count {
            let instant = Date(timeIntervalSince1970: 1_791_374_400 + Double(index - 2) * 86_400) // Oct 7, 2026 noon UTC at index 2
            let capture = CaptureResult(
                media: .photo(try await engine.capturePhoto(flash: .off, silent: true)), window: .init(),
                capturedAt: CaptureTime(instant: instant, timeZone: .gmt)
            )
            let draft = MomentDraft(
                capture: capture, caption: "",
                window: SelfieWindowFrame(frame: CGRect(x: 266.7, y: 111.1, width: 112, height: 150), preview: CGSize(width: 402, height: 536)),
                promptID: nil,
                place: ReviewPlace(label: "Oakland", latitude: 37.80, longitude: -122.27, precision: .exact, source: .manual)
            )
            ids.append(try await saver.save(draft).id)
        }
        return try MovieStore(context: context, store: store).create(
            title: "October 2026", source: MovieSourceRule(kind: .selection, momentIDs: ids), length: .quick,
            aspectRatio: .portrait9x16, fit: .fill, momentIDs: ids
        )
    }

    private func editor(_ tool: MovieEditorModel.Tool) async throws -> MovieEditorModel {
        let model = MovieEditorModel(project: try await project(), library: library)
        model.tool = tool
        model.select(2)
        for clip in model.clips { if let id = clip.moment?.id { await model.tiles.load(id) } }
        return model
    }

    private func page(_ view: some View) -> some View {
        NavigationStack { view }.environment(AppRouter()).environment(\.mediaLibrary, library)
    }

    private let variants = [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge)]

    /// F06.
    @Test func clips() async throws {
        let model = try await editor(.clips)
        assertScreenSnapshots(of: page(MovieEditorView(model: model, export: {})), variants: variants)
        // rev-library: in Arabic the timeline still runs left to right, the playhead on its clip.
        assertScreenSnapshots(of: page(MovieEditorView(model: model, export: {})), variants: [SnapshotVariant(.iPhone, .light, language: "ar")])
    }

    @Test func clipsOnDuo() async throws {
        let model = try await editor(.clips)
        assertScreenSnapshots(of: page(MovieEditorView(model: model, export: {})).onDuo(), variants: SnapshotVariant.duo)
    }

    /// X04: on iPad the tools and their panel are on the right of the stage and timeline.
    @Test func clipsOnIPad() async throws {
        let model = try await editor(.clips)
        assertScreenSnapshots(
            of: page(MovieEditorView(model: model, export: {})),
            variants: [SnapshotVariant(.iPadLandscape, .light), SnapshotVariant(.iPad, .light)]
        )
    }

    /// F07.
    @Test func shape() async throws {
        let model = try await editor(.shape)
        model.setPlacement(.topRight)
        assertScreenSnapshots(of: page(MovieEditorView(model: model, export: {})), variants: [SnapshotVariant(.iPhone, .light)])
    }

    /// N25 (FX01): Old film on the picked clip.
    @Test func look() async throws {
        let model = try await editor(.look)
        model.setLook(VideoLook(kind: .oldFilm), forClip: true, dragging: false)
        assertScreenSnapshots(of: page(MovieEditorView(model: model, export: {})), variants: [SnapshotVariant(.iPhone, .light)])
    }

    /// F08.
    @Test func captions() async throws {
        let model = try await editor(.text)
        assertScreenSnapshots(of: page(MovieEditorView(model: model, export: {})), variants: [SnapshotVariant(.iPhone, .light)])
    }

    /// F09.
    @Test func audio() async throws {
        let model = try await editor(.audio)
        // rev-library: in Arabic the level sliders still fill left to right, as the scrubber does.
        assertScreenSnapshots(of: page(MovieEditorView(model: model, export: {})), variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .light, language: "ar")])
    }

    /// F09 with the person's voice recorded over the movie: named as theirs, with its level.
    @Test func audioWithVoice() async throws {
        let model = try await editor(.audio)
        let recorded = try CaptureFiles.temporaryURL("m4a")
        try SimulatedVoiceRecorder.writeTone(to: recorded, seconds: 2)
        model.addVoiceover(at: recorded)
        assertScreenSnapshots(of: page(MovieEditorView(model: model, export: {})), variants: [SnapshotVariant(.iPhone, .light)])
    }

    /// U50: a text card first, an Atmosphere dot, a muted clip; the playhead in the lead shows U54's badge.
    @Test func timeline() async throws {
        let model = try await editor(.clips)
        model.addCard()
        model.setTransition(.atmosphere, at: 2)
        model.select(3)
        model.setClipSound(false)
        model.select(2)
        model.seek(to: model.starts[2] + 0.3)
        assertScreenSnapshots(of: page(MovieEditorView(model: model, export: {})), variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark)])
    }

    /// TX01: a word picked on the picture, a sticker, confetti and fireworks on the Effects lane.
    @Test func effects() async throws {
        let model = try await editor(.effects)
        model.seek(to: 1)
        model.addOverlay(.confetti)
        model.seek(to: 6)
        model.addOverlay(.fireworks)
        model.seek(to: 3)
        model.addOverlay(.sticker, sticker: .heart)
        model.placeOverlay(center: CGPoint(x: 0.7, y: 0.75), rotation: -12)
        model.seek(to: 2)
        model.commitWord(nil, text: "Hooray!", font: .bold, color: .sun, backing: .outline)
        model.placeOverlay(rotation: 8)
        await model.settled()
        assertScreenSnapshots(
            of: page(MovieEditorView(model: model, export: {})),
            variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, language: "ar")]
        )
    }

    /// TX02.
    @Test func addOverSheet() async throws {
        let model = try await editor(.effects)
        assertScreenSnapshots(of: sheet(AddOverSheet(model: model, word: {})), variants: variants)
    }

    /// TX03.
    @Test func wordSheet() async throws {
        let model = try await editor(.effects)
        model.commitWord(nil, text: "Hooray!", font: .bold, color: .sun, backing: .outline)
        let word = try #require(model.selectedOverlay)
        let initial = WordSheet.Word(text: word.text, font: word.font, color: word.color, backing: word.backing)
        assertScreenSnapshots(of: page(WordSheet(initial: initial) { _ in }), variants: variants)
    }

    private func sheet(_ view: some View) -> some View {
        page(view.background(ColorToken.canvas.color.ignoresSafeArea()))
    }

    /// U51.
    @Test func cardSheet() async throws {
        let model = try await editor(.text)
        model.addCard()
        model.setCardText("The long way home", of: try #require(model.selectedCard))
        assertScreenSnapshots(of: sheet(CardSheet(model: model)), variants: variants)
    }

    /// U52.
    @Test func clipSheet() async throws {
        let model = try await editor(.clips)
        model.setCameraLayout(.sideBySide)
        assertScreenSnapshots(of: sheet(ClipSheet(model: model)), variants: variants)
    }

    /// U53.
    @Test func transitionSheet() async throws {
        let model = try await editor(.clips)
        model.setTransition(.atmosphere, at: 2)
        assertScreenSnapshots(of: sheet(TransitionSheet(model: model, index: 2)), variants: variants)
    }

    /// The editor's sheets no snapshot draws, at the height they open with, and the full-screen preview.
    @Test func sheetsFitSmallScreens() async throws {
        let model = try await editor(.clips)
        assertFitsSmallScreens(page(TrimSheet(model: model)), sheetHeight: 260)
        assertFitsSmallScreens(page(TitleSheet(model: model)), sheetHeight: 320)
        assertFitsSmallScreens(page(ReplaceSheet(model: model)))
        assertFitsSmallScreens(page(MoviePreviewView(model: model, export: {})))
    }

    /// F11.
    @Test func exportOptions() async throws {
        let model = MovieExportModel(project: try await project(), library: library, freeSpace: { 12_000_000_000 })
        // On the canvas, as MovieExportView puts it.
        assertScreenSnapshots(of: page(MovieExportOptions(model: model, cover: nil).background(ColorToken.canvas.color.ignoresSafeArea())), variants: variants)
    }

    /// F12.
    /// P3c: a mood alone's frame in the movie, as the exporter draws it.
    @Test func moodCardFrame() throws {
        let canvas = CGSize(width: 402, height: 714)
        let card = try #require(MovieComposer.cardImage(
            "Long walk by the river", look: .paper, mood: MoviePlan.Clip.MoodCard(face: .calm, name: "Calm"), still: nil, canvas: canvas
        ))
        let image = try #require(CIContext().createCGImage(card, from: card.extent))
        assertScreenSnapshots(
            of: Image(uiImage: UIImage(cgImage: image)).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.black),
            variants: [SnapshotVariant(.iPhone, .light)]
        )
    }

    @Test func rendering() {
        assertScreenSnapshots(
            of: page(MovieRendering(progress: 0.42, remaining: 20, cover: nil, cancel: {}).background(ColorToken.canvas.color.ignoresSafeArea())),
            variants: [SnapshotVariant(.iPhone, .light)]
        )
    }

    /// P8.13: iOS 26 takes exports on; its turn never comes in a snapshot.
    @MainActor
    private final class Continuation: ContinuedExportScheduler {
        let isAvailable = true
        func submit(title: String, run: @escaping @MainActor (any ContinuedExportTask) -> Void) -> Bool { true }
    }

    /// JJ01: "You can leave MimoDays while the movie is being made." above Export movie.
    @Test func exportOptionsYouCanLeave() async throws {
        let model = MovieExportModel(project: try await project(), library: library, freeSpace: { 12_000_000_000 }, continuation: Continuation())
        assertScreenSnapshots(
            of: page(MovieExportOptions(model: model, cover: nil).background(ColorToken.canvas.color.ignoresSafeArea())),
            variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge)] + SnapshotVariant.languages
        )
    }

    /// JJ02: running with iOS - Back to Movies, Cancel export; and queued, "Waiting to export…".
    @Test func renderingInTheBackground() {
        assertScreenSnapshots(
            of: page(MovieRendering(progress: 0.42, remaining: 20, cover: nil, away: .iOS, cancel: {}).background(ColorToken.canvas.color.ignoresSafeArea())),
            variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge)]
                + SnapshotVariant.languages
        )
        assertScreenSnapshots(
            of: page(MovieRendering(progress: nil, remaining: nil, cover: nil, away: .iOS, cancel: {}).background(ColorToken.canvas.color.ignoresSafeArea())),
            variants: [SnapshotVariant(.iPhone, .light)],
            testName: "renderingWaiting"
        )
        assertScreenSnapshots(
            of: page(MovieRendering(progress: 0.1, remaining: nil, cover: nil, away: .stayOpen, cancel: {}).background(ColorToken.canvas.color.ignoresSafeArea())),
            variants: [SnapshotVariant(.iPhone, .light)],
            testName: "renderingStayOpen"
        )
    }

    /// JJ05.
    @Test func exportCanceledAndStopped() {
        for canceled in [true, false] {
            assertScreenSnapshots(
                of: page(MovieExportEnded(canceled: canceled, again: {}, back: {}).background(ColorToken.canvas.color.ignoresSafeArea())),
                variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark)] + SnapshotVariant.languages,
                testName: canceled ? "exportCanceled" : "exportStopped"
            )
        }
    }

    /// JJ03: Movies' row for the export under way.
    @Test func moviesExportRow() async throws {
        let model = MovieExportModel(project: try await project(), library: library, freeSpace: { nil }, continuation: Continuation())
        model.project.title = "October 2026"
        model.start()
        assertScreenSnapshots(
            of: page(ExportRow(export: model, image: nil).padding(16).frame(maxHeight: .infinity, alignment: .top).background(ColorToken.canvas.color.ignoresSafeArea())),
            variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge), SnapshotVariant(.iPhone, .light, rightToLeft: true)]
        )
    }

    /// F13.
    @Test func ready() {
        let render = MovieRender(relativePath: "derived/x.mp4", renderedAt: .now, duration: 64, resolution: .p1080, byteCount: 95_000_000)
        assertScreenSnapshots(
            of: page(MovieReady(title: "October 2026", render: render, url: URL(filePath: "/tmp/x.mp4"), cover: nil, done: {})
                .background(ColorToken.canvas.color.ignoresSafeArea())),
            variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark)]
        )
    }

    /// F14.
    @Test func failed() async throws {
        let model = MovieExportModel(project: try await project(), library: library, freeSpace: { 1000 })
        model.start()
        assertScreenSnapshots(
            of: page(MovieExportFailed(model: model, failure: .space(needed: 95_000_000), backToEditor: {})
                .background(ColorToken.canvas.color.ignoresSafeArea())),
            variants: [SnapshotVariant(.iPhone, .light)]
        )
    }

    /// F15.
    @Test func movie() async throws {
        let project = try await project()
        project.title = "September 2026"
        project.render = MovieRender(
            relativePath: "derived/x.mp4", renderedAt: Date(timeIntervalSince1970: 1_790_856_000), duration: 62, resolution: .p1080, byteCount: 1
        )
        let tiles = MemoriesModel(context: context, store: store, thumbnails: ThumbnailPipeline())
        if let id = MovieStore.liveClips(of: project).first?.moment?.id { await tiles.load(id) }
        assertScreenSnapshots(of: page(MoviePageView(project: project, library: library, tiles: tiles)), variants: variants)
    }
}
