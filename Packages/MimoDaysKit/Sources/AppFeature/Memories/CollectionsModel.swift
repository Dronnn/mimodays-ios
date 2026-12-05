import Core
import Foundation
import Observation
import os
import Persistence
import SwiftData
import UIKit

/// Writes collections. A collection only groups moments: removing a moment from one, or deleting it, never
/// touches the moment (only its `CollectionMembership` goes).
@MainActor
struct CollectionStore {
    let context: ModelContext

    /// The new collection goes first. Nil for a name that is only spaces.
    @discardableResult
    func create(_ title: String, with momentIDs: [UUID] = []) throws -> UUID? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let first = try context.fetch(FetchDescriptor<MomentCollection>(sortBy: [SortDescriptor(\.sortOrder)])).first?.sortOrder ?? 1
        let collection = MomentCollection(title: title, sortOrder: first - 1)
        context.insert(collection)
        try add(momentIDs, to: collection)
        try save()
        return collection.id
    }

    func rename(_ id: UUID, to title: String) throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let collection = try collection(id) else { return }
        collection.title = title
        try save()
    }

    /// The collection and its memberships go; every moment stays.
    func delete(_ id: UUID) throws {
        guard let collection = try collection(id) else { return }
        context.delete(collection)
        try save()
    }

    /// Moments not in it yet go to the end, in the order given.
    func add(_ momentIDs: [UUID], to id: UUID) throws {
        guard let collection = try collection(id) else { return }
        try add(momentIDs, to: collection)
        try save()
    }

    func remove(_ momentIDs: Set<UUID>, from id: UUID) throws {
        guard let collection = try collection(id) else { return }
        for membership in collection.memberships where membership.moment.map({ momentIDs.contains($0.id) }) ?? true {
            context.delete(membership)
        }
        if let cover = collection.coverMomentID, momentIDs.contains(cover) { collection.coverMomentID = nil }
        try save()
    }

    /// The collections a moment is in.
    func collectionIDs(of momentID: UUID) throws -> Set<UUID> {
        guard let moment = try moment(momentID) else { return [] }
        return Set(moment.memberships.compactMap(\.collection?.id))
    }

    /// Puts the moment in exactly these collections, without saving (Edit moment saves it all at once).
    func place(_ momentID: UUID, in ids: Set<UUID>) throws {
        guard let moment = try moment(momentID) else { return }
        for membership in moment.memberships where !ids.contains(membership.collection?.id ?? UUID()) {
            context.delete(membership)
        }
        let current = Set(moment.memberships.compactMap(\.collection?.id))
        for id in ids.subtracting(current) {
            guard let collection = try collection(id) else { continue }
            try add([momentID], to: collection)
        }
    }

    private func add(_ momentIDs: [UUID], to collection: MomentCollection) throws {
        let present = Set(collection.memberships.compactMap(\.moment?.id))
        var position = (collection.memberships.map(\.position).max() ?? -1) + 1
        for id in momentIDs where !present.contains(id) {
            guard let moment = try moment(id) else { continue }
            context.insert(CollectionMembership(collection: collection, moment: moment, position: position))
            position += 1
        }
    }

    func collection(_ id: UUID) throws -> MomentCollection? {
        var descriptor = FetchDescriptor<MomentCollection>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func moment(_ id: UUID) throws -> Moment? {
        var descriptor = FetchDescriptor<Moment>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func save() throws {
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }
}

/// One collection as M11 shows it. Moments in Recently deleted don't count.
struct CollectionSummary: Equatable, Identifiable {
    var id: UUID
    var title: String
    var count: Int
    /// The cover's thumbnail: the chosen cover, else the newest moment.
    var coverPath: String?
    /// N31: closed by the pattern; its card is covered until the locks are open.
    var isLocked = false
}

/// M11: every collection, newest first, with its cover and count.
@MainActor
@Observable
final class CollectionsModel {
    private(set) var collections: [CollectionSummary] = []
    private(set) var isLoaded = false
    /// Moments in Recently deleted (M16's row at the bottom of M11).
    private(set) var deletedCount = 0
    /// By the cover's file: a collection whose cover moment was removed or trashed shows its new cover, not the old one.
    private(set) var covers: [String: UIImage] = [:]

    let library: MediaLibrary
    private let logger = Logger(subsystem: "MimoDays", category: "Collections")

    init(library: MediaLibrary) {
        self.library = library
    }

    var store: CollectionStore { CollectionStore(context: library.context) }

    func refresh() {
        do {
            // N31: a collection in the vault shows nowhere but the vault.
            collections = try library.context.fetch(FetchDescriptor<MomentCollection>(
                predicate: #Predicate { !$0.isInVault }, sortBy: [SortDescriptor(\.sortOrder)]
            )).map(Self.summary)
            deletedCount = try library.context.fetchCount(FetchDescriptor<Moment>(predicate: #Predicate { $0.deletedAt != nil && !$0.isInVault }))
            let paths = Set(collections.compactMap(\.coverPath))
            covers = covers.filter { paths.contains($0.key) }
        } catch {
            logger.error("Reading collections failed: \(error.localizedDescription, privacy: .public)")
        }
        isLoaded = true
    }

    static func summary(_ collection: MomentCollection) -> CollectionSummary {
        let alive = collection.memberships.compactMap(\.moment).filter { $0.deletedAt == nil && !$0.isInVault }
        // N27: a locked moment is never a collection's cover.
        let locks = collection.modelContext.map { MomentLocks(context: $0) } ?? MomentLocks()
        let shown = alive.filter { !locks.isLocked($0) }
        let cover = shown.first { $0.id == collection.coverMomentID } ?? shown.max { $0.capturedAt < $1.capturedAt }
        return CollectionSummary(
            id: collection.id, title: collection.title, count: alive.count,
            // The picture alone, as designed: a composed thumbnail's window would be cut by the wide crop.
            coverPath: cover.flatMap { MomentSummary($0).mainPath ?? $0.media.first { $0.role == .thumbnail }?.relativePath },
            isLocked: collection.isLocked
        )
    }

    func loadCover(_ summary: CollectionSummary) async {
        guard let path = summary.coverPath, covers[path] == nil, let url = try? library.store.url(for: path),
              let image = try? await library.thumbnails.thumbnail(for: url, maxPixelSize: 480) else { return }
        covers[path] = UIImage(cgImage: image)
    }

    @discardableResult
    func create(_ title: String) -> UUID? {
        do {
            return try store.create(title)
        } catch {
            logger.error("Creating a collection failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}

/// M12: one collection's moments, oldest first, like a story.
@MainActor
@Observable
final class CollectionModel {
    let id: UUID
    private(set) var title = ""
    private(set) var items: [MemoryItem] = []
    private(set) var details: [UUID: TileDetail] = [:]
    /// By thumbnail file, so a moment whose picture was edited shows the new one.
    private var images: [String: UIImage] = [:]
    private(set) var cover: UIImage?
    /// False once the collection is gone (deleted here or elsewhere, or moved to the vault).
    private(set) var exists = true
    /// N31: closed by the pattern; it opens with the locks.
    private(set) var isLocked = false

    let library: MediaLibrary
    private var coverPath: String?
    private let logger = Logger(subsystem: "MimoDays", category: "Collections")

    init(id: UUID, library: MediaLibrary) {
        self.id = id
        self.library = library
    }

    var store: CollectionStore { CollectionStore(context: library.context) }

    /// The first and last local days, yyyymmdd.
    var span: (first: Int, last: Int)? {
        // By day, not by order: a moment taken later can fall on an earlier local day (another time zone).
        let days = items.map(\.localDay)
        guard let first = days.min(), let last = days.max() else { return nil }
        return (first, last)
    }

    func refresh() {
        guard let collection = try? store.collection(id), !collection.isInVault else {
            exists = false
            return
        }
        title = collection.title
        isLocked = collection.isLocked
        // Once each, even if the store holds two rows for one moment (an older restore could).
        var seen = Set<UUID>()
        let moments = collection.memberships.compactMap(\.moment).filter { $0.deletedAt == nil && !$0.isInVault && seen.insert($0.id).inserted }
            .sorted { $0.capturedAt < $1.capturedAt }
        let locks = MomentLocks(context: library.context)
        items = moments.map {
            MemoryItem($0, locks: locks)
        }
        details = Dictionary(uniqueKeysWithValues: moments.map {
            ($0.id, TileDetail(
                thumbnailPath: $0.media.first { $0.role == .thumbnail }?.relativePath,
                duration: $0.mediaType == .video ? $0.media.compactMap(\.duration).max() : nil,
                hasVoiceNote: !$0.voiceNotes.isEmpty,
                excerpt: $0.paperExcerpt(limit: TextMoment.tileExcerptLimit)
            ))
        })
        let path = CollectionsModel.summary(collection).coverPath
        if path != coverPath { cover = nil }
        coverPath = path
    }

    func image(_ id: UUID) -> UIImage? {
        details[id]?.thumbnailPath.flatMap { images[$0] }
    }

    func load(_ id: UUID) async {
        guard let path = details[id]?.thumbnailPath, images[path] == nil, let url = try? library.store.url(for: path),
              let image = try? await library.thumbnails.thumbnail(for: url, maxPixelSize: MemoriesModel.tilePixels) else { return }
        images[path] = UIImage(cgImage: image)
    }

    func loadCover() async {
        guard cover == nil, let path = coverPath, let url = try? library.store.url(for: path),
              let image = try? await library.thumbnails.thumbnail(for: url, maxPixelSize: 1000),
              // The cover changed while this one was drawn.
              path == coverPath else { return }
        cover = UIImage(cgImage: image)
    }

    func rename(_ title: String) {
        perform { try store.rename(id, to: title) }
    }

    func delete() {
        perform { try store.delete(id) }
        exists = false
    }

    func remove(_ momentID: UUID) {
        perform { try store.remove([momentID], from: id) }
    }

    /// N31 CL02: Lock this collection / Unlock this collection.
    func setLocked(_ locked: Bool) {
        perform {
            guard let collection = try store.collection(id) else { return }
            try MomentLocks.setCollectionLocked(locked, collection, in: library.context)
        }
        refresh()
    }

    /// N31 CL02: the collection and every moment in it go to the vault.
    func moveToVault() {
        perform {
            guard let collection = try store.collection(id) else { return }
            try MomentVault.move(collection, intoVault: true, in: library.context)
        }
        refresh()
    }

    func add(_ momentIDs: [UUID]) {
        perform { try store.add(momentIDs, to: id) }
    }

    private func perform(_ change: () throws -> Void) {
        do {
            try change()
        } catch {
            logger.error("Changing the collection failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
