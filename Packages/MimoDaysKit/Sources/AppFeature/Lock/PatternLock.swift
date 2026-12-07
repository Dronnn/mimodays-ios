import CryptoKit
import Foundation
import Observation
import Persistence
import Security
import SwiftData

/// N27: one line through the dots of a square grid. The dots are numbered row by row from the top leading one.
struct Pattern: Equatable, Sendable {
    /// Dots on a side: 3, 4 or 5, picked when the pattern is set.
    let grid: Int
    let dots: [Int]

    static let grids = [3, 4, 5]
    static let fewestDots = 4

    var isLongEnough: Bool { dots.count >= Self.fewestDots }

    /// The dots a straight move from one dot to another passes right over, in order: drawing from a corner to the
    /// far corner of a row takes the dot between too, as on Android's pattern lock.
    static func between(_ from: Int, _ to: Int, grid: Int) -> [Int] {
        let (fromRow, fromColumn) = (from / grid, from % grid)
        let (rowStep, columnStep) = (to / grid - fromRow, to % grid - fromColumn)
        let steps = gcd(abs(rowStep), abs(columnStep))
        guard steps > 1 else { return [] }
        return (1..<steps).map { step in
            (fromRow + rowStep / steps * step) * grid + fromColumn + columnStep / steps * step
        }
    }

    private static func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
}

/// Keeps the pattern's salted hash. Only the hash, the salt and the grid size are kept, never the dots.
protocol PatternKeeper: AnyObject {
    func load() -> Data?
    /// Nothing is kept, for certain: not a Keychain that can't be read yet after a restart.
    var isGone: Bool { get }
    /// False when it couldn't be kept (or removed).
    @discardableResult func save(_ data: Data?) -> Bool
}

/// N27: the pattern for App Lock, locked moments and the vault. Set by drawing it twice; checked against a salted
/// SHA-256 kept in iCloud Keychain, the same on all their devices. There is no way back from a forgotten pattern (Andrew,
/// 2026-12-04): no account, no reset, no Face ID around it. After five wrong tries each next try waits longer:
/// 30 seconds, 1, 5, then 15 minutes; nothing is ever erased. A screen lock, not encryption.
@MainActor
@Observable
final class PatternLock {
    enum Check: Equatable {
        case right
        case wrong
        /// Too many wrong tries: the pad waits until then.
        case waiting(until: Date)
        /// There's no pattern on this device any more (turned off on another): Face ID or the passcode opens (R11).
        case gone
    }

    /// The grid of the pattern that's set; nil when there's none (or it couldn't be read yet).
    var grid: Int? {
        if storedGrid == nil, isKept { storedGrid = Self.read(keeper)?.grid }
        return storedGrid
    }
    private var storedGrid: Int?
    /// A pattern was set on this install. Kept apart from the Keychain, so a Keychain that can't be read for a moment
    /// never reads as "no pattern" and lets App Lock fall back to Face ID alone.
    private var isKept: Bool
    /// Set while the pad waits after too many wrong tries.
    private(set) var waitUntil: Date?

    var isSet: Bool { isKept }

    static let freeTries = 5
    /// The waits after the free tries, the last one repeating.
    static let waits: [TimeInterval] = [30, 60, 300, 900]

    @ObservationIgnored private let keeper: PatternKeeper
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var failures: Int

    private struct Stored: Codable {
        var grid: Int
        var salt: Data
        var hash: Data
    }

    private static let failuresKey = "patternFailures"
    private static let waitKey = "patternWaitUntil"
    /// Written with the pattern, and when one comes from iCloud Keychain. Kept apart from the Keychain so one that
    /// can't be read for a moment still counts as set.
    private static let keptKey = "patternKept"
    /// The pattern was written into iCloud Keychain (1.0.9).
    private static let syncedKey = "patternSynced"

    /// No pattern on this device while something is locked or in the vault (a new iPhone before iCloud Keychain brings
    /// it, iCloud Keychain off, turned off on another device, a backup restored): Memories says so once per launch
    /// and offers a new one. Nothing is opened or changed (docs/pattern-requirements.md R1, R4).
    var showsNoPatternNotice = false
    @ObservationIgnored private var noticeGiven = false
    @ObservationIgnored private let protectedDataAvailable: () -> Bool

    /// `protectedDataAvailable`: false in a launch before the first unlock after a restart, when neither the settings
    /// nor the Keychain can be read: nothing is cleared then (R6).
    init(
        keeper: PatternKeeper = KeychainPatternKeeper(), defaults: UserDefaults? = .standard, now: @escaping () -> Date = Date.init,
        protectedDataAvailable: @escaping () -> Bool = { true }
    ) {
        self.keeper = keeper
        self.defaults = defaults
        self.now = now
        self.protectedDataAvailable = protectedDataAvailable
        Self.reconcile(keeper, defaults, readable: protectedDataAvailable())
        let grid = Self.read(keeper)?.grid
        storedGrid = grid
        // Without defaults (tests, UI tests) the Keychain alone says.
        // R6: before the first unlock nothing can be read; counted as set until it can (refresh on coming forward).
        isKept = !protectedDataAvailable() || Self.counts(keeper, defaults, read: grid != nil)
        failures = defaults?.integer(forKey: Self.failuresKey) ?? 0
        let wait = defaults?.double(forKey: Self.waitKey) ?? 0
        waitUntil = wait > 0 ? Date(timeIntervalSinceReferenceDate: wait) : nil
    }

    /// The kept mark follows the Keychain: a pattern that came from another device counts as set; one certainly gone
    /// (turned off elsewhere, never brought) doesn't, and its wrong tries go with it. A pre-1.0.9 one moves to iCloud.
    private static func reconcile(_ keeper: PatternKeeper, _ defaults: UserDefaults?, readable: Bool) {
        guard readable, let defaults else { return }
        let present = keeper.load()
        if present != nil, !defaults.bool(forKey: keptKey) {
            defaults.set(true, forKey: keptKey)
        } else if present == nil, defaults.bool(forKey: keptKey), keeper.isGone {
            for key in [keptKey, failuresKey, waitKey] { defaults.removeObject(forKey: key) }
        }
        if let present, !defaults.bool(forKey: syncedKey), keeper.save(present) { defaults.set(true, forKey: syncedKey) }
    }

    /// Set when it was kept here, read now, or there but unreadable for a moment (a new iPhone has no kept mark yet):
    /// only a Keychain certainly without it counts as none (R1, R6).
    private static func counts(_ keeper: PatternKeeper, _ defaults: UserDefaults?, read: Bool) -> Bool {
        guard let defaults else { return read }
        return read || defaults.bool(forKey: keptKey) || !keeper.isGone
    }

    /// Back in the foreground, or a pattern that couldn't be read: the pattern may have come or gone meanwhile (R5, R11).
    func refresh() {
        // R6: before the first unlock nothing can be read; what was known stays.
        guard protectedDataAvailable() else { return }
        Self.reconcile(keeper, defaults, readable: true)
        let stored = Self.read(keeper)
        isKept = Self.counts(keeper, defaults, read: stored != nil)
        // A read that failed for a moment keeps the grid known: the pad stays the pattern's size.
        if let stored { storedGrid = stored.grid } else if !isKept { storedGrid = nil }
        if !isKept {
            failures = 0
            waitUntil = nil
        }
    }

    /// R4: says once per launch when nothing guards what's locked or in the vault here.
    func noteIfUnguarded(in context: ModelContext) {
        guard !isSet, !noticeGiven, Self.guardsAnything(in: context) else { return }
        noticeGiven = true
        showsNoPatternNotice = true
    }

    /// Something is locked or in the vault: with no pattern here, Face ID or the passcode stands in for it (R4).
    static func guardsAnything(in context: ModelContext) -> Bool {
        let moments = (try? context.fetchCount(FetchDescriptor<Moment>(predicate: #Predicate { $0.isLocked || $0.isInVault }))) ?? 0
        let days = (try? context.fetchCount(FetchDescriptor<LockedDay>())) ?? 0
        let collections = (try? context.fetchCount(FetchDescriptor<MomentCollection>(predicate: #Predicate { $0.isLocked || $0.isInVault }))) ?? 0
        return moments + days + collections > 0
    }

    /// A first pattern, set with no old one to draw: not over one that came from iCloud Keychain meanwhile (R5).
    @discardableResult
    func setFirst(_ pattern: Pattern) -> Bool {
        refresh()
        return !isSet && set(pattern)
    }

    /// Keeps a new pattern in place of the old one; the wrong tries start over. False when it couldn't be kept: the
    /// old one (or none) stays.
    @discardableResult
    func set(_ pattern: Pattern) -> Bool {
        precondition(pattern.isLongEnough && Pattern.grids.contains(pattern.grid))
        var salt = Data(count: 16)
        guard salt.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }) == errSecSuccess,
              let data = try? JSONEncoder().encode(Stored(grid: pattern.grid, salt: salt, hash: Self.hash(pattern, salt: salt))),
              keeper.save(data)
        else { return false }
        defaults?.set(true, forKey: Self.keptKey)
        defaults?.set(true, forKey: Self.syncedKey)
        isKept = true
        storedGrid = pattern.grid
        resetTries()
        return true
    }

    /// Turns the pattern off, on every device of theirs. False when the Keychain kept it.
    @discardableResult
    func remove() -> Bool {
        guard keeper.save(nil) else { return false }
        defaults?.removeObject(forKey: Self.keptKey)
        isKept = false
        storedGrid = nil
        resetTries()
        return true
    }

    /// Checks a drawn pattern, counting the wrong ones.
    func check(_ dots: [Int]) -> Check {
        if let waitUntil, now() < waitUntil { return .waiting(until: waitUntil) }
        guard let stored = Self.read(keeper) else {
            // Not counted: it couldn't be checked.
            refresh()
            return isSet ? .wrong : .gone
        }
        if Self.hash(Pattern(grid: stored.grid, dots: dots), salt: stored.salt) == stored.hash {
            resetTries()
            return .right
        }
        failures += 1
        defaults?.set(failures, forKey: Self.failuresKey)
        guard failures >= Self.freeTries else { return .wrong }
        let wait = Self.waits[min(failures - Self.freeTries, Self.waits.count - 1)]
        let until = now().addingTimeInterval(wait)
        waitUntil = until
        defaults?.set(until.timeIntervalSinceReferenceDate, forKey: Self.waitKey)
        return .waiting(until: until)
    }

    /// The pad's wait ran out: draw again.
    func waitEnded() {
        guard let waitUntil else { return }
        // R11: a pattern turned off elsewhere ends the wait at once, not when it runs out.
        guard now() >= waitUntil else { return refresh() }
        self.waitUntil = nil
        defaults?.removeObject(forKey: Self.waitKey)
    }

    /// Delete All: this iPhone's wrong tries go; the pattern stays, being theirs on every device.
    func forgetTries() { resetTries() }

    private func resetTries() {
        failures = 0
        waitUntil = nil
        defaults?.removeObject(forKey: Self.failuresKey)
        defaults?.removeObject(forKey: Self.waitKey)
    }

    private static func read(_ keeper: PatternKeeper) -> Stored? {
        keeper.load().flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
    }

    private static func hash(_ pattern: Pattern, salt: Data) -> Data {
        var input = salt
        input.append(Data("\(pattern.grid):\(pattern.dots.map(String.init).joined(separator: ","))".utf8))
        return Data(SHA256.hash(data: input))
    }
}

/// The pattern's record in iCloud Keychain: the same pattern on every iPhone and iPad of the person's, readable once
/// the device has been unlocked after a restart. A pattern kept on this iPhone only (before 1.0.9) is still read, and
/// is moved into iCloud Keychain the next time it's written.
final class KeychainPatternKeeper: PatternKeeper {
    private func query(synced: CFTypeRef) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "MimoDays.pattern",
            kSecAttrAccount as String: "pattern",
            kSecAttrSynchronizable as String: synced,
        ]
    }

    func load() -> Data? {
        // The synced one first.
        for synced in [kCFBooleanTrue!, kCFBooleanFalse!] {
            var query = query(synced: synced)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: AnyObject?
            if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data { return data }
        }
        return nil
    }

    var isGone: Bool { SecItemCopyMatching(query(synced: kSecAttrSynchronizableAny) as CFDictionary, nil) == errSecItemNotFound }

    /// Updates the synced item in place (or adds it), so a failed write never leaves no pattern at all; then the one
    /// kept on this iPhone only goes. Nil removes the pattern everywhere.
    func save(_ data: Data?) -> Bool {
        guard let data else {
            let status = SecItemDelete(query(synced: kSecAttrSynchronizableAny) as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let synced = query(synced: kCFBooleanTrue!)
        var status = SecItemUpdate(synced as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = synced
            item.merge(update) { $1 }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { return false }
        SecItemDelete(query(synced: kCFBooleanFalse!) as CFDictionary)
        return true
    }
}

/// For tests and previews.
final class MemoryPatternKeeper: PatternKeeper {
    private var data: Data?

    init(_ data: Data? = nil) { self.data = data }

    /// Set to make the next saves fail.
    var fails = false

    /// Set to read as a Keychain that can't be read yet: nothing loads, but it isn't gone.
    var unreadable = false

    func load() -> Data? { unreadable ? nil : data }
    var isGone: Bool { !unreadable && data == nil }
    func save(_ data: Data?) -> Bool {
        guard !fails else { return false }
        self.data = data
        return true
    }
}
