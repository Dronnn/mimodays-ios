@testable import AppFeature
@testable import Core
import Foundation
import Persistence
import SwiftData
import Testing
import TestSupport

/// N27: locked moments and locked days.
@MainActor
struct MomentLocksTests {
    private let container = try! TestStore.container()
    private var context: ModelContext { container.mainContext }

    /// 2026-11-11 23:00 in New York.
    private static let lateInNewYork = Date(timeIntervalSince1970: 1_794_456_000)

    @discardableResult
    private func insert(_ instant: Date = lateInNewYork) -> Moment {
        let moment = Moment(
            captured: CaptureTime(instant: instant, timeZone: TimeZone(identifier: "America/New_York")!), origin: .manual, mediaType: .photo, createdAt: .now
        )
        context.insert(moment)
        return moment
    }

    private func library() throws -> MediaLibrary {
        let store = try MediaStore(root: FileManager.default.temporaryDirectory.appending(path: "Locks-\(UUID().uuidString)"))
        return MediaLibrary(context: context, store: store, thumbnails: ThumbnailPipeline())
    }

    /// The card's ••• (PL06): locked at once, and the card knows whether its day is locked too.
    @Test func aMomentIsLockedFromItsCard() async throws {
        let moment = insert()
        try context.save()
        let library = try library()
        let viewer = MomentViewerModel(pager: MomentPager(ids: [moment.id], start: moment.id), library: library)
        await viewer.load(moment.id)
        viewer.setLocked(true, moment.id)
        #expect(viewer.moments[moment.id]?.isLocked == true && moment.isLocked)
        try MomentLocks.setDayLocked(true, moment.localDay, in: context)
        let again = MomentViewerModel(pager: MomentPager(ids: [moment.id], start: moment.id), library: library)
        await again.load(moment.id)
        #expect(again.moments[moment.id]?.isLockedWithDay == true)
    }

    /// PL09: a locked day covers its moments, the ones added later too; Memories' items carry it.
    @Test func aLockedDayCoversItsMomentsInMemories() throws {
        let first = insert()
        try context.save()
        let store = try MediaStore(root: FileManager.default.temporaryDirectory.appending(path: "Locks-\(UUID().uuidString)"))
        let model = MemoriesModel(context: context, store: store, thumbnails: ThumbnailPipeline())
        model.setDayLocked(true, first.localDay)
        let later = insert(Self.lateInNewYork.addingTimeInterval(-60))
        try context.save()
        model.refresh()
        #expect(model.days[first.localDay]?.allSatisfy(\.isLocked) == true)
        #expect(MomentLocks(context: context).isLocked(later) && !later.isLocked)
        model.setDayLocked(false, first.localDay)
        #expect(model.days[first.localDay]?.contains(where: \.isLocked) == false)
    }

    /// Locked moments never come back on their own: On this day, widgets, automatic movies.
    @Test func lockedMomentsStayOutOfMemories() throws {
        let locked = insert()
        let open = insert(Self.lateInNewYork.addingTimeInterval(-60))
        try MomentLocks.setLocked(true, locked, in: context)
        #expect(MemoryVisibility(context: context).visible([locked, open]).map(\.id) == [open.id])
    }

    /// N31: a locked collection covers its moments everywhere, the ones added later too, until it's unlocked; a
    /// moment locked on its own stays locked.
    @Test func aLockedCollectionCoversItsMoments() throws {
        let first = insert()
        let ownLock = insert(Self.lateInNewYork.addingTimeInterval(-60))
        ownLock.isLocked = true
        let collection = MomentCollection(title: "Italy", sortOrder: 0)
        context.insert(collection)
        context.insert(CollectionMembership(collection: collection, moment: first, position: 0))
        context.insert(CollectionMembership(collection: collection, moment: ownLock, position: 1))
        try MomentLocks.setCollectionLocked(true, collection, in: context)
        let later = insert(Self.lateInNewYork.addingTimeInterval(-120))
        context.insert(CollectionMembership(collection: collection, moment: later, position: 2))
        try context.save()
        let locks = MomentLocks(context: context)
        #expect(locks.isLocked(first) && locks.isLocked(later) && locks.isLockedWithItsCollection(first))
        #expect(!first.isLocked, "its own lock untouched")
        #expect(MemoryVisibility(context: context).visible([first, later]).isEmpty)
        try MomentLocks.setCollectionLocked(false, collection, in: context)
        let open = MomentLocks(context: context)
        #expect(!open.isLocked(first) && !open.isLocked(later) && open.isLocked(ownLock))
    }

    /// PL01c Turn pattern off: every lock goes, and the vault's moments come back.
    @Test func turningThePatternOffOpensEverything() throws {
        let locked = insert()
        let vaulted = insert(Self.lateInNewYork.addingTimeInterval(-60))
        try MomentLocks.setLocked(true, locked, in: context)
        vaulted.isInVault = true
        try MomentLocks.setDayLocked(true, 2026_11_10, in: context)
        let collection = MomentCollection(title: "Italy", sortOrder: 0)
        collection.isLocked = true
        let vaultedCollection = MomentCollection(title: "Rome", sortOrder: 1)
        vaultedCollection.isInVault = true
        context.insert(collection)
        context.insert(vaultedCollection)
        try MomentLocks.openEverything(in: context)
        #expect(!locked.isLocked && !vaulted.isInVault)
        #expect(!collection.isLocked && !vaultedCollection.isInVault)
        #expect(try context.fetchCount(FetchDescriptor<LockedDay>()) == 0)
    }
}

/// N27: the vault.
@MainActor
struct VaultTests {
    private let container = try! TestStore.container()
    private var context: ModelContext { container.mainContext }
    private static let lateInNewYork = Date(timeIntervalSince1970: 1_794_456_000)

    @discardableResult
    private func insert(_ instant: Date = lateInNewYork) -> Moment {
        let moment = Moment(
            captured: CaptureTime(instant: instant, timeZone: TimeZone(identifier: "America/New_York")!), origin: .manual, mediaType: .photo, createdAt: .now
        )
        context.insert(moment)
        return moment
    }

    private func model(vault: Bool) throws -> MemoriesModel {
        let store = try MediaStore(root: FileManager.default.temporaryDirectory.appending(path: "Vault-\(UUID().uuidString)"))
        let model = MemoriesModel(context: context, store: store, thumbnails: ThumbnailPipeline())
        model.showsVault = vault
        model.refresh()
        return model
    }

    /// In: gone from Memories, the vault alone shows it; out: back on its own day.
    @Test func aMomentMovesInAndOut() throws {
        let moved = insert()
        let stays = insert(Self.lateInNewYork.addingTimeInterval(-60))
        try context.save()
        let memories = try model(vault: false)
        #expect(memories.moveToVault([moved.id]))
        #expect(memories.allIDs == [stays.id])
        #expect(try model(vault: true).allIDs == [moved.id])
        try MomentVault.move([moved.id], intoVault: false, in: context)
        memories.refresh()
        #expect(Set(memories.allIDs) == [moved.id, stays.id] && moved.localDay == stays.localDay)
    }

    /// PL13 Delete: gone at once, never in Recently deleted.
    @Test func deletingFromTheVaultIsForGood() throws {
        let moment = insert()
        moment.isInVault = true
        try context.save()
        let store = try MediaStore(root: FileManager.default.temporaryDirectory.appending(path: "Vault-\(UUID().uuidString)"))
        try MomentVault.deleteForever([moment.id], in: context, store: store)
        #expect(try context.fetchCount(FetchDescriptor<Moment>()) == 0)
    }

    /// N31: a collection goes in with all its moments and leaves Collections; out, all of it comes back.
    @Test func aCollectionMovesInAndOutWhole() throws {
        let inside = insert()
        let stays = insert(Self.lateInNewYork.addingTimeInterval(-60))
        let collection = MomentCollection(title: "Italy", sortOrder: 0)
        context.insert(collection)
        context.insert(CollectionMembership(collection: collection, moment: inside, position: 0))
        try context.save()
        try MomentVault.move(collection, intoVault: true, in: context)
        #expect(collection.isInVault && inside.isInVault && !stays.isInVault)
        #expect(try model(vault: false).allIDs == [stays.id])
        let collections = CollectionsModel(library: MediaLibrary(
            context: context, store: try MediaStore(root: FileManager.default.temporaryDirectory.appending(path: "Vault-\(UUID().uuidString)")),
            thumbnails: ThumbnailPipeline()
        ))
        collections.refresh()
        #expect(collections.collections.isEmpty)
        try MomentVault.move(collection, intoVault: false, in: context)
        collections.refresh()
        #expect(!inside.isInVault && collections.collections.map(\.id) == [collection.id])
    }

    /// N31: a moment in two collections in the vault stays there when one comes out. R13: one in Recently deleted
    /// stays there, seen; put back, it goes into the vault with its collection.
    @Test func aSharedMomentStaysWithTheCollectionStillInTheVault() throws {
        let shared = insert()
        let deleted = insert(Self.lateInNewYork.addingTimeInterval(-60))
        deleted.deletedAt = .now
        let italy = MomentCollection(title: "Italy", sortOrder: 0)
        let rome = MomentCollection(title: "Rome", sortOrder: 1)
        context.insert(italy)
        context.insert(rome)
        context.insert(CollectionMembership(collection: italy, moment: shared, position: 0))
        context.insert(CollectionMembership(collection: italy, moment: deleted, position: 1))
        context.insert(CollectionMembership(collection: rome, moment: shared, position: 0))
        try context.save()
        try MomentVault.move(italy, intoVault: true, in: context)
        try MomentVault.move(rome, intoVault: true, in: context)
        #expect(!deleted.isInVault)
        let store = try MediaStore(root: FileManager.default.temporaryDirectory.appending(path: "Vault-\(UUID().uuidString)"))
        try DeletionStore(context: context, store: store).recover([deleted.id])
        #expect(deleted.deletedAt == nil && deleted.isInVault)
        try MomentVault.move(italy, intoVault: false, in: context)
        #expect(shared.isInVault && !deleted.isInVault)
        try MomentVault.move(rome, intoVault: false, in: context)
        #expect(!shared.isInVault)
    }

    /// R13: a Recently deleted moment in two collections in the vault stays in Recently deleted when one comes out.
    @Test func aDeletedSharedMomentStaysOutOfTheVault() throws {
        let deleted = insert()
        let italy = MomentCollection(title: "Italy", sortOrder: 0)
        let rome = MomentCollection(title: "Rome", sortOrder: 1)
        context.insert(italy)
        context.insert(rome)
        context.insert(CollectionMembership(collection: italy, moment: deleted, position: 0))
        context.insert(CollectionMembership(collection: rome, moment: deleted, position: 0))
        deleted.deletedAt = .now
        try context.save()
        try MomentVault.move(italy, intoVault: true, in: context)
        try MomentVault.move(rome, intoVault: true, in: context)
        try MomentVault.move(italy, intoVault: false, in: context)
        #expect(!deleted.isInVault)
    }

    /// PL09: a day's moments all go.
    @Test func aDayMovesToTheVault() throws {
        let first = insert()
        let second = insert(Self.lateInNewYork.addingTimeInterval(-60))
        try context.save()
        try MomentVault.moveDay(first.localDay, in: context)
        #expect(first.isInVault && second.isInVault)
        #expect(try model(vault: false).allIDs.isEmpty)
    }
}
