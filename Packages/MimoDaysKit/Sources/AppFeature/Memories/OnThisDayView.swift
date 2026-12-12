import Core
import DesignSystem
import Foundation
import Observation
import os
import Persistence
import SwiftData
import SwiftUI

/// One earlier year's moments on today's month and day, oldest first.
struct OnThisDayYear: Equatable, Identifiable {
    var year: Int
    var yearsAgo: Int
    var moments: [MomentSummary]

    var id: Int { year }
}

/// M14: today's month and day in every earlier year, the nearest year first.
@MainActor
@Observable
final class OnThisDayModel {
    private(set) var years: [OnThisDayYear] = []
    private(set) var isLoaded = false
    private(set) var images: [TilePicture: UIImage] = [:]
    /// yyyymmdd of today, in the device's zone; read again on every refresh, so a screen kept open past midnight
    /// moves on to the new day (rev-library).
    private(set) var today: Int

    private let library: MediaLibrary
    private let clock: any DateProvider
    private let calendar: Calendar
    private let logger = Logger(subsystem: "MimoDays", category: "OnThisDay")

    init(library: MediaLibrary, clock: any DateProvider = SystemDateProvider(), calendar: Calendar = .current) {
        self.library = library
        self.clock = clock
        self.calendar = calendar
        today = LocalDay(clock.now(), in: calendar.timeZone).key
    }

    /// Every moment, in the order shown, for swiping in the viewer.
    var ids: [UUID] { years.flatMap { $0.moments.map(\.id) } }

    func refresh() async {
        today = LocalDay(clock.now(), in: calendar.timeZone).key
        let monthDay = today % 10_000
        let year = today / 10_000
        let keys = (1...100).map { (year - $0) * 10_000 + monthDay }
        let descriptor = FetchDescriptor<Moment>(
            predicate: #Predicate { $0.deletedAt == nil && !$0.isInVault && keys.contains($0.localDay) },
            sortBy: [SortDescriptor(\.localDay, order: .reverse), SortDescriptor(\.capturedAt)]
        )
        do {
            let moments = MemoryVisibility(context: library.context).visible(try library.context.fetch(descriptor))
            years = Dictionary(grouping: moments) { $0.localDay / 10_000 }
                .map { OnThisDayYear(year: $0.key, yearsAgo: year - $0.key, moments: $0.value.map(MomentSummary.init)) }
                .sorted { $0.year > $1.year }
        } catch {
            logger.error("Reading On this day failed: \(error.localizedDescription, privacy: .public)")
        }
        isLoaded = true
        let shown = years.flatMap(\.moments)
        images = images.filter { picture, _ in shown.contains { $0.picture == picture || $0.window == picture } }
        for moment in shown {
            await load(moment.picture, DayModel.photoPixels)
            await load(moment.window, DayModel.selfiePixels)
        }
    }

    func image(_ picture: TilePicture?) -> UIImage? {
        picture.flatMap { images[$0] }
    }

    private func load(_ picture: TilePicture?, _ size: Int) async {
        guard let picture, images[picture] == nil, let image = try? await picture.load(library.store, library.thumbnails, maxPixelSize: size) else { return }
        images[picture] = image
    }
}

struct OnThisDayScreen: View {
    @Environment(\.mediaLibrary) private var library
    var body: some View {
        if let library { ModelHost({ OnThisDayModel(library: library) }) { OnThisDayHost(model: $0) } }
    }
}

private struct OnThisDayHost: View {
    @State var model: OnThisDayModel
    var body: some View { OnThisDayView(model: model) }
}

/// M14: the title with its star, "November 11 in earlier years", then each year's moments as cards with captions.
/// "Make a movie of these" starts the wizard with every moment shown.
struct OnThisDayView: View {
    let model: OnThisDayModel
    @Environment(AppRouter.self) private var router

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("On this day", bundle: .module)
                    .textStyle(.screenTitle)
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .overlay(alignment: .topTrailing) {
                        Icon.markStarSolo.image
                            .resizable()
                            .frame(width: 28, height: 28.9)
                            .foregroundStyle(ColorToken.accentApricot.color)
                            .offset(x: 42, y: -4)
                            .accessibilityHidden(true)
                    }
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 20)
                Text("On this day subtitle: \(Text(MemoriesView.dayDate(model.today), format: Date.FormatStyle(timeZone: .gmt).month(.wide).day()))", bundle: .module)
                    .textStyle(.noteMeta)
                    .foregroundStyle(ColorToken.textSecondary.color)
                    .padding(.horizontal, 22)
                    .padding(.top, 4)
                if model.years.isEmpty, model.isLoaded {
                    empty.padding(.top, 72)
                }
                ForEach(model.years) { year in
                    yearLabel(year)
                        .textStyle(.labelCaps)
                        .foregroundStyle(ColorToken.textSecondary.color)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, 20)
                        .padding(.top, year == model.years.first ? 18 : 30)
                    ForEach(year.moments) { moment in
                        MomentTileLink(MemoriesRoute.moment(MomentPager(ids: model.ids, start: moment.id, origin: .onThisDay))) {
                            card(moment)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 8)
                    }
                }
                if !model.years.isEmpty {
                    Button { router.open(.newMovie(MovieSourceRule(kind: .onThisDay, momentIDs: model.ids))) } label: {
                        Text("Make a movie of these", bundle: .module)
                    }
                    .buttonStyle(SoftButtonStyle())
                    .padding(.horizontal, 20)
                    .padding(.top, 32)
                    .accessibilityIdentifier("onThisDay.movie")
                }
            }
            .padding(.bottom, 24)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
        .navigationTitle(Text("On this day", bundle: .module))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task { await model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { _ in Task { await model.refresh() } }
        // Midnight or a new time zone while it stays open.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            Task { await model.refresh() }
        }
    }

    /// "1 YEAR AGO · 2025".
    private func yearLabel(_ year: OnThisDayYear) -> Text {
        Text("Years ago and year: \(Text("\(year.yearsAgo) years back", bundle: .module)) · \(Text(verbatim: String(year.year)))", bundle: .module)
    }

    private func card(_ moment: MomentSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Color(hex: 0x9C8573)
                .overlay {
                    if moment.mediaType == .text {
                        PaperTileFace(excerpt: moment.excerpt, face: moment.paperFace, glyphSize: 20, isLarge: true)
                    } else if let image = model.image(moment.picture) {
                        Image(uiImage: image).filling()
                    }
                }
                .aspectRatio(370 / 210, contentMode: .fit)
                .clipShape(DayCardBlob())
                .overlay(alignment: .topTrailing) {
                    if let selfie = moment.window {
                        SelfieWindow(media: model.image(selfie).map { .image(Image(uiImage: $0)) } ?? .placeholder)
                            .frame(width: 48, height: SelfieWindowStyle.height(forWidth: 48))
                            .padding(.top, 10)
                            .padding(.trailing, 19)
                    }
                }
                .environment(\.layoutDirection, .leftToRight)
                .accessibilityElement()
                .accessibilityLabel(MemoryTile.kind(moment.mediaType, face: moment.paperFace))
                .accessibilityAddTraits(.isImage)
                .padding(.horizontal, 16)
            if let caption = moment.title ?? moment.place {
                Text(caption)
                    .textStyle(.dayCaption)
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 18)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("onThisDay.moment")
    }

    private var empty: some View {
        VStack(spacing: 0) {
            ExplainerArt(glyph: .explainerClock)
            Text("Nothing on this day yet", bundle: .module)
                .textStyle(.emptyTitle)
                .foregroundStyle(ColorToken.textPrimary.color)
                .padding(.top, 16)
                .accessibilityAddTraits(.isHeader)
            Text("Moments from today will be here next year.", bundle: .module)
                .textStyle(.body)
                .foregroundStyle(ColorToken.textBody.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
                .padding(.horizontal, 34)
        }
        .frame(maxWidth: .infinity)
    }
}
