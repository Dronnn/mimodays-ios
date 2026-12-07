import Foundation
import Persistence
import SwiftData

/// N27: which moments are under the pattern. A moment is locked on its own (`Moment.isLocked`) or with its day
/// (`LockedDay`, which also covers moments added to that day later) or with its collection (N31, which also covers
/// moments added to it later). Locked moments show everywhere as a cover, a locked collection's not even on the map;
/// the vault's moments show nowhere but the vault.
struct MomentLocks {
    /// Days locked as a whole (`Moment.localDay` keys).
    let lockedDays: Set<Int>
    /// Moments in a locked collection (N31).
    let inLockedCollections: Set<UUID>
    /// The locked days couldn't be read: every day counts as locked rather than any showing open.
    private var allDaysLocked = false

    init(lockedDays: Set<Int> = [], inLockedCollections: Set<UUID> = []) {
        self.lockedDays = lockedDays
        self.inLockedCollections = inLockedCollections
    }

    init(context: ModelContext) {
        do {
            let days = try context.fetch(FetchDescriptor<LockedDay>()).map(\.localDay)
            let collections = try context.fetch(FetchDescriptor<MomentCollection>(predicate: #Predicate { $0.isLocked }))
            lockedDays = Set(days)
            inLockedCollections = Set(collections.flatMap { $0.memberships.compactMap { $0.moment?.id } })
        } catch {
            lockedDays = []
            inLockedCollections = []
            allDaysLocked = true
        }
    }

    func isLocked(_ moment: Moment) -> Bool {
        moment.isLocked || isDayLocked(moment.localDay) || isLockedWithItsCollection(moment)
    }

    /// Locked by a collection it's in: unlocking it is the collection's choice, and the map leaves it out while the
    /// locks are closed (Andrew, 2026-12-05: "на карте должно быть пусто").
    func isLockedWithItsCollection(_ moment: Moment) -> Bool {
        allDaysLocked || inLockedCollections.contains(moment.id)
    }

    /// Locked by its day rather than on its own: unlocking it is the day's choice.
    func isLockedWithItsDay(_ moment: Moment) -> Bool {
        isDayLocked(moment.localDay)
    }

    func isDayLocked(_ day: Int) -> Bool {
        allDaysLocked || lockedDays.contains(day)
    }

    // MARK: Changes

    /// Locks or unlocks one moment; saved at once. Unlocking it leaves a locked day as it is.
    static func setLocked(_ locked: Bool, _ moment: Moment, in context: ModelContext) throws {
        moment.isLocked = locked
        try save(context)
    }

    /// Locks or unlocks a whole day; unlocking it leaves moments locked on their own as they are.
    static func setDayLocked(_ locked: Bool, _ day: Int, in context: ModelContext, now: Date = Date()) throws {
        let existing = try context.fetch(FetchDescriptor<LockedDay>(predicate: #Predicate { $0.localDay == day }))
        if locked, existing.isEmpty {
            context.insert(LockedDay(localDay: day, createdAt: now))
        } else if !locked {
            existing.forEach(context.delete)
        }
        try save(context)
    }

    /// N31: locks or unlocks a whole collection; unlocking it leaves moments locked on their own or by their day.
    static func setCollectionLocked(_ locked: Bool, _ collection: MomentCollection, in context: ModelContext) throws {
        collection.isLocked = locked
        try save(context)
    }

    /// N27 PL01c Turn pattern off: every lock goes and the vault's moments and collections come back to Memories.
    static func openEverything(in context: ModelContext) throws {
        let moments = try context.fetch(FetchDescriptor<Moment>(predicate: #Predicate { $0.isLocked || $0.isInVault }))
        let days = try context.fetch(FetchDescriptor<LockedDay>())
        let collections = try context.fetch(FetchDescriptor<MomentCollection>(predicate: #Predicate { $0.isLocked || $0.isInVault }))
        for moment in moments {
            moment.isLocked = false
            moment.isInVault = false
        }
        for collection in collections {
            collection.isLocked = false
            collection.isInVault = false
        }
        days.forEach(context.delete)
        try save(context)
    }

    /// A change that didn't save is taken back, so a later save of something else never writes it.
    private static func save(_ context: ModelContext) throws {
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Days were relabelled (Settings › Memories › Days): each locked day moves with its moments, as hidden days do.
    /// Called with each moment's day before the change, in the same save as the new days.
    static func remapLockedDays(_ context: ModelContext, oldDays: [UUID: Int]) throws {
        let rules = try context.fetch(FetchDescriptor<LockedDay>())
        guard !rules.isEmpty else { return }
        let locked = Set(rules.map(\.localDay))
        let moves = try context.fetch(FetchDescriptor<Moment>()).map { (from: oldDays[$0.id] ?? $0.localDay, to: $0.localDay) }
        let wanted = MemoryVisibility.remapped(locked, moves)
        for rule in rules where !wanted.contains(rule.localDay) { context.delete(rule) }
        for day in wanted.subtracting(locked) { context.insert(LockedDay(localDay: day)) }
    }
}
