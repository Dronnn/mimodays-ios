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
/// SHA-256 kept in the Keychain on this iPhone only. There is no way back from a forgotten pattern (Andrew,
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
    /// Written with the pattern. A Keychain item outlives the app; without this mark it's from an earlier install
    /// whose moments are gone, so it goes.
    private static let keptKey = "patternKept"
    /// The pattern was rewritten to go with this iPhone's encrypted backup and Quick Start (1.0.9).
    private static let movesKey = "patternMovesWithPhone"

    /// What was locked and the vault's moments were opened, there being no pattern to open them with: Memories says
    /// so once and offers a new pattern.
    var showsOpenedNotice = false
    /// `protectedDataAvailable`: false in a launch before the first unlock after a restart, when neither the settings
    /// nor the Keychain can be read: nothing is cleared then.
    init(
        keeper: PatternKeeper = KeychainPatternKeeper(), defaults: UserDefaults? = .standard, now: @escaping () -> Date = Date.init,
        protectedDataAvailable: Bool = true
    ) {
        self.keeper = keeper
        self.defaults = defaults
        self.now = now
        if protectedDataAvailable, defaults?.bool(forKey: Self.keptKey) != true, defaults != nil, keeper.load() != nil { keeper.save(nil) }
        // Set on another iPhone whose settings came here without the pattern: there's none to draw, so none is set.
        if protectedDataAvailable, let defaults, defaults.bool(forKey: Self.keptKey), keeper.isGone {
            for key in [Self.keptKey, Self.failuresKey, Self.waitKey] { defaults.removeObject(forKey: key) }
        }
        // Kept from before 1.0.9 for this iPhone only: written again so it goes with the phone to the next one.
        if let defaults, defaults.bool(forKey: Self.keptKey), !defaults.bool(forKey: Self.movesKey), let data = keeper.load(), keeper.save(data) {
            defaults.set(true, forKey: Self.movesKey)
        }
        let grid = Self.read(keeper)?.grid
        storedGrid = grid
        // Without defaults (tests, UI tests) the Keychain alone says.
        isKept = defaults.map { $0.bool(forKey: Self.keptKey) } ?? (grid != nil)
        failures = defaults?.integer(forKey: Self.failuresKey) ?? 0
        let wait = defaults?.double(forKey: Self.waitKey) ?? 0
        waitUntil = wait > 0 ? Date(timeIntervalSinceReferenceDate: wait) : nil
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
        defaults?.set(true, forKey: Self.movesKey)
        isKept = true
        storedGrid = pattern.grid
        resetTries()
        return true
    }

    /// Turns the pattern off. False when the Keychain kept it.
    @discardableResult
    func remove() -> Bool {
        guard keeper.save(nil) else { return false }
        defaults?.removeObject(forKey: Self.keptKey)
        isKept = false
        storedGrid = nil
        resetTries()
        return true
    }

    /// With no pattern set, every lock and the vault are opened (a phone moved here without its pattern, or a restore
    /// that brought them): nothing stays where no pattern can reach it. True when something was opened.
    @discardableResult
    func openWhatNoPatternGuards(in context: ModelContext) -> Bool {
        guard !isSet else { return false }
        let moments = (try? context.fetchCount(FetchDescriptor<Moment>(predicate: #Predicate { $0.isLocked || $0.isInVault }))) ?? 0
        let days = (try? context.fetchCount(FetchDescriptor<LockedDay>())) ?? 0
        let collections = (try? context.fetchCount(FetchDescriptor<MomentCollection>(predicate: #Predicate { $0.isLocked || $0.isInVault }))) ?? 0
        guard moments + days + collections > 0, (try? MomentLocks.openEverything(in: context)) != nil else { return false }
        showsOpenedNotice = true
        return true
    }

    /// Checks a drawn pattern, counting the wrong ones.
    func check(_ dots: [Int]) -> Check {
        if let waitUntil, now() < waitUntil { return .waiting(until: waitUntil) }
        guard let stored = Self.read(keeper) else { return .wrong }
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
        guard let waitUntil, now() >= waitUntil else { return }
        self.waitUntil = nil
        defaults?.removeObject(forKey: Self.waitKey)
    }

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

/// The pattern's record in the Keychain, readable once the iPhone has been unlocked after a restart. It goes with the
/// phone's encrypted backup and Quick Start to a new iPhone, as the settings that say it's set do; never to iCloud
/// Keychain.
final class KeychainPatternKeeper: PatternKeeper {
    private let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "MimoDays.pattern",
        kSecAttrAccount as String: "pattern",
    ]

    func load() -> Data? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    var isGone: Bool { SecItemCopyMatching(query as CFDictionary, nil) == errSecItemNotFound }

    /// Updates the item in place, so a failed write never leaves no pattern at all.
    func save(_ data: Data?) -> Bool {
        guard let data else {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        var item = query
        item.merge(update) { $1 }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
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
