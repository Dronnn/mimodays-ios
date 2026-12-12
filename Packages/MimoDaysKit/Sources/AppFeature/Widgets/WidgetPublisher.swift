import Core
import Foundation
import os
import Persistence
import SwiftData
import UIKit
import WidgetFeature
import WidgetKit

/// P8.2: hands On this day and Random memory what they show. Eligible moments only (not deleted, not hidden); words
/// only unless Show photos in widgets is on; nothing at all under App Lock. The archive stays the source of truth:
/// the shelf is rewritten whole each time. The archive is read off the main thread: it's done after every save and on
/// every return to the app (P15.7).
struct WidgetPublisher: Sendable {
    let container: ModelContainer
    let store: MediaStore
    let shelf: WidgetShelf?
    let reload: @MainActor @Sendable () -> Void
    private let logger = Logger(subsystem: "MimoDays", category: "Widgets")

    /// The newest publish or purge of each shelf: one still reading when another came writes nothing, so the pictures
    /// never come back after App Lock, the opt-out or Delete all data.
    @MainActor private static var newest: [URL: Int] = [:]

    init(
        context: ModelContext, store: MediaStore, shelf: WidgetShelf?,
        reload: @escaping @MainActor @Sendable () -> Void = { WidgetCenter.shared.reloadAllTimelines() }
    ) {
        container = context.container
        self.store = store
        self.shelf = shelf
        self.reload = reload
    }

    /// On this day is worked out for a week ahead: the widget can't read the archive.
    static let days = 7
    static let randomPool = 24
    static let pixels = 360

    @MainActor
    func publish(privacy: PrivacySettings, language: String, now: Date = Date(), calendar: Calendar = .current) async {
        guard let shelf else { return }
        let turn = Self.newest[shelf.directory, default: 0] + 1
        Self.newest[shelf.directory] = turn
        do {
            if privacy.appLock {
                try shelf.write(.locked(language: language), images: [:])
            } else {
                let (payload, images) = await Task.detached(priority: .utility) {
                    let payload = payload(showsPhotos: privacy.widgetPhotos, language: language, now: now, calendar: calendar)
                    return (payload, await images(for: payload, existing: shelf.imageNames))
                }.value
                guard Self.newest[shelf.directory] == turn else { return }
                try shelf.write(payload, images: images)
            }
        } catch {
            logger.error("Writing the widgets' shelf failed: \(error.localizedDescription, privacy: .public)")
            shelf.purge()
        }
        reload()
    }

    /// Something was saved (a day locked, a moment deleted): what's being read now may be out of date and isn't written.
    /// A fresh publish follows.
    @MainActor
    static func invalidate(_ shelf: WidgetShelf?) {
        if let shelf { newest[shelf.directory, default: 0] += 1 }
    }

    /// Delete all data: the widgets' copies go at once.
    @MainActor
    func purge() {
        if let shelf { Self.newest[shelf.directory, default: 0] += 1 }
        shelf?.purge()
        reload()
    }

    func payload(showsPhotos: Bool, language: String, now: Date, calendar: Calendar) -> WidgetPayload {
        let context = ModelContext(container)
        let visibility = MemoryVisibility(context: context)
        let days = (0..<Self.days).compactMap { calendar.date(byAdding: .day, value: $0, to: now) }
            .map { WidgetContent.dayKey($0, calendar: calendar) }
        // Each day's own earlier years: a week across New Year has days of two years.
        let keys = days.flatMap { day in (1...100).map { (day / 10_000 - $0) * 10_000 + day % 10_000 } }
        let candidates = visibility.visible(fetch(context, #Predicate { $0.deletedAt == nil && !$0.isInVault && keys.contains($0.localDay) }))
        // The nearest earlier year with moments on the day's month and day, as Today's On this day.
        let onThisDay = days.compactMap { today -> WidgetPayload.Day? in
            let year = today / 10_000
            let sameDay = candidates.filter { $0.localDay % 10_000 == today % 10_000 && $0.localDay / 10_000 < year }
                .sorted { ($0.localDay, $0.capturedAt) > ($1.localDay, $1.capturedAt) }
            guard let cover = sameDay.first else { return nil }
            let count = sameDay.count { $0.localDay == cover.localDay }
            return WidgetPayload.Day(today: today, count: count, cover: memory(cover, showsPhotos: showsPhotos))
        }
        // N14.4: this month's moments, hidden ones too (a count shows nothing of them).
        let month = days[0] / 100
        let monthMoments = (try? context.fetchCount(FetchDescriptor<Moment>(
            predicate: #Predicate { $0.deletedAt == nil && !$0.isInVault && $0.localDay > month * 100 && $0.localDay < month * 100 + 100 }
        ))) ?? 0
        return WidgetPayload(
            showsPhotos: showsPhotos, language: language, firstDay: days[0], lastDay: days[days.count - 1],
            onThisDay: onThisDay, random: randomPool(visibility, in: context).map { memory($0, showsPhotos: showsPhotos) },
            month: month, monthMoments: monthMoments
        )
    }

    /// A sample of the archive, picked by identifier so a big archive isn't loaded whole.
    private func randomPool(_ visibility: MemoryVisibility, in context: ModelContext) -> [Moment] {
        let alive = (try? context.fetchIdentifiers(FetchDescriptor<Moment>(predicate: #Predicate { $0.deletedAt == nil && !$0.isInVault }))) ?? []
        let sample = Set(alive.shuffled().prefix(Self.randomPool * 2))
        guard !sample.isEmpty else { return [] }
        return Array(visibility.visible(fetch(context, #Predicate { sample.contains($0.persistentModelID) })).shuffled().prefix(Self.randomPool))
    }

    private func memory(_ moment: Moment, showsPhotos: Bool) -> WidgetPayload.Memory {
        let kind: WidgetPayload.Kind = switch moment.mediaType {
        case .text: .text
        case .video: .video
        case .photo: moment.media.contains { $0.role == .livePhotoMotion } ? .livePhoto : .photo
        }
        let hasPicture = showsPhotos && kind != .text && moment.media.contains { $0.role == .thumbnail }
        return WidgetPayload.Memory(
            id: moment.id, day: moment.localDay, place: moment.location?.placeLabel, kind: kind,
            image: hasPicture ? "\(moment.id.uuidString).jpg" : nil
        )
    }

    /// Small pictures for those not on the shelf yet, from each moment's own thumbnail.
    private func images(for payload: WidgetPayload, existing: Set<String>) async -> [String: Data] {
        let context = ModelContext(container)
        var images: [String: Data] = [:]
        for name in payload.images.subtracting(existing) {
            guard let id = UUID(uuidString: String(name.dropLast(4))),
                  let moment = try? context.fetch(FetchDescriptor<Moment>(predicate: #Predicate { $0.id == id })).first,
                  let path = moment.media.first(where: { $0.role == .thumbnail })?.relativePath,
                  let url = try? store.url(for: path),
                  let image = await ImageDecoding.thumbnail(url, maxPixelSize: Self.pixels),
                  let data = try? await ImageEncoding.run({ try ThumbnailPipeline.jpegData(image) })
            else { continue }
            images[name] = data
        }
        return images
    }

    private func fetch(_ context: ModelContext, _ predicate: Predicate<Moment>) -> [Moment] {
        do {
            return try context.fetch(FetchDescriptor<Moment>(predicate: predicate))
        } catch {
            logger.error("Reading moments for the widgets failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }
}
