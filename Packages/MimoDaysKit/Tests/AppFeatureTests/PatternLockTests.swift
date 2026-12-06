@testable import AppFeature
import Core
import Foundation
import Persistence
import SwiftData
import Testing
import TestSupport

@MainActor
struct PatternLockTests {
    private let defaults = UserDefaults(suiteName: UUID().uuidString)!
    private let time = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let keeper = MemoryPatternKeeper()

    private func makeLock(at time: Date) -> PatternLock {
        PatternLock(keeper: keeper, defaults: defaults, now: { time })
    }

    @Test func aSetPatternOpensAndOthersDont() {
        let lock = makeLock(at: time)
        #expect(!lock.isSet)
        lock.set(Pattern(grid: 4, dots: [0, 5, 10, 15]))
        #expect(lock.isSet && lock.grid == 4)
        #expect(lock.check([0, 5, 10, 15]) == .right)
        #expect(lock.check([15, 10, 5, 0]) == .wrong)
        #expect(lock.check([0, 5, 10]) == .wrong)
    }

    @Test func onlyTheHashIsKept() throws {
        makeLock(at: time).set(Pattern(grid: 3, dots: [0, 1, 2, 5, 8]))
        let kept = try #require(keeper.load())
        let text = String(decoding: kept, as: UTF8.self)
        #expect(!text.contains("0,1,2,5,8"))
    }

    @Test func fiveWrongTriesThenGrowingWaits() {
        let lock = makeLock(at: time)
        lock.set(Pattern(grid: 3, dots: [0, 1, 2, 5]))
        for _ in 1..<PatternLock.freeTries { #expect(lock.check([8, 7, 6, 3]) == .wrong) }
        #expect(lock.check([8, 7, 6, 3]) == .waiting(until: time.addingTimeInterval(30)))
        // Even the right one waits.
        #expect(lock.check([0, 1, 2, 5]) == .waiting(until: time.addingTimeInterval(30)))

        let later = makeLock(at: time.addingTimeInterval(31))
        #expect(later.waitUntil == time.addingTimeInterval(30), "the wait outlives the app")
        later.waitEnded()
        #expect(later.check([8, 7, 6, 3]) == .waiting(until: time.addingTimeInterval(31 + 60)))
        let laterStill = makeLock(at: time.addingTimeInterval(200))
        laterStill.waitEnded()
        #expect(laterStill.check([0, 1, 2, 5]) == .right)
        #expect(laterStill.waitUntil == nil)
        for _ in 1..<PatternLock.freeTries { #expect(laterStill.check([8, 7, 6, 3]) == .wrong) }
    }

    @Test func theLongestWaitRepeats() {
        var now = time
        let lock = PatternLock(keeper: keeper, defaults: defaults, now: { now })
        lock.set(Pattern(grid: 3, dots: [0, 1, 2, 5]))
        var waits: [TimeInterval] = []
        for _ in 0..<(PatternLock.freeTries + 5) {
            if case let .waiting(until) = lock.check([8, 7, 6, 3]) { waits.append(until.timeIntervalSince(now)); now = until; lock.waitEnded() }
        }
        #expect(waits == [30, 60, 300, 900, 900, 900])
    }

    @Test func turningItOffForgetsIt() {
        let lock = makeLock(at: time)
        lock.set(Pattern(grid: 5, dots: [0, 6, 12, 18, 24]))
        lock.remove()
        #expect(!lock.isSet && keeper.load() == nil)
        #expect(lock.check([0, 6, 12, 18, 24]) == .wrong)
    }

    /// iCloud Keychain brings it from their other iPhone or iPad (or from before MimoDays was installed again): set here.
    @Test func aPatternFromAnotherDeviceIsSetHere() {
        makeLock(at: time).set(Pattern(grid: 3, dots: [0, 1, 2, 5]))
        let fresh = UserDefaults(suiteName: UUID().uuidString)!
        let other = PatternLock(keeper: keeper, defaults: fresh, now: { time })
        #expect(other.isSet && other.check([0, 1, 2, 5]) == .right)
        #expect(PatternLock(keeper: keeper, defaults: fresh, now: { time }).isSet)
    }

    @Test func aPatternThatCantBeKeptLeavesTheOldOne() {
        let lock = makeLock(at: time)
        lock.set(Pattern(grid: 3, dots: [0, 1, 2, 5]))
        keeper.fails = true
        #expect(!lock.set(Pattern(grid: 4, dots: [0, 1, 2, 3])))
        #expect(!lock.remove())
        #expect(lock.grid == 3 && lock.check([0, 1, 2, 5]) == .right)
    }

    /// A Keychain that can't be read at launch never reads as "no pattern".
    @Test func anUnreadableKeychainStillCountsAsSet() {
        makeLock(at: time).set(Pattern(grid: 3, dots: [0, 1, 2, 5]))
        let blank = MemoryPatternKeeper()
        blank.unreadable = true
        let lock = PatternLock(keeper: blank, defaults: defaults, now: { time })
        #expect(lock.isSet && lock.grid == nil)
        #expect(lock.check([0, 1, 2, 5]) == .wrong)
    }

    /// Moved to a new iPhone whose Keychain has no pattern: none is set, so nothing waits for one that can't be drawn.
    @Test func aPatternThatDidntComeAlongIsntSet() {
        makeLock(at: time).set(Pattern(grid: 3, dots: [0, 1, 2, 5]))
        let lock = PatternLock(keeper: MemoryPatternKeeper(), defaults: defaults, now: { time })
        #expect(!lock.isSet && lock.check([0, 1, 2, 5]) == .wrong)
        #expect(!PatternLock(keeper: MemoryPatternKeeper(), defaults: defaults, now: { time }).isSet)
    }

    /// Before the first unlock after a restart nothing can be read, so nothing is cleared.
    @Test func nothingIsClearedBeforeTheFirstUnlock() {
        makeLock(at: time).set(Pattern(grid: 3, dots: [0, 1, 2, 5]))
        let early = PatternLock(keeper: MemoryPatternKeeper(), defaults: defaults, now: { time }, protectedDataAvailable: false)
        #expect(early.isSet)
        #expect(makeLock(at: time).check([0, 1, 2, 5]) == .right)
    }

    /// With no pattern, what was locked and the vault open, and Memories says so once; with one, nothing changes.
    @Test func withNoPatternEverythingLockedOpens() throws {
        let container = try TestStore.container()
        let context = container.mainContext
        let locked = Moment(captured: CaptureTime(instant: time, timeZone: .gmt), origin: .manual, mediaType: .photo, createdAt: time)
        locked.isLocked = true
        let hidden = Moment(captured: CaptureTime(instant: time, timeZone: .gmt), origin: .manual, mediaType: .photo, createdAt: time)
        hidden.isInVault = true
        context.insert(locked)
        context.insert(hidden)
        context.insert(LockedDay(localDay: locked.localDay))
        try context.save()

        let set = makeLock(at: time)
        set.set(Pattern(grid: 3, dots: [0, 1, 2, 5]))
        #expect(!set.openWhatNoPatternGuards(in: context) && locked.isLocked)

        let none = PatternLock(keeper: MemoryPatternKeeper(), defaults: UserDefaults(suiteName: UUID().uuidString)!, now: { time })
        #expect(none.openWhatNoPatternGuards(in: context) && none.showsOpenedNotice)
        let days = try context.fetchCount(FetchDescriptor<LockedDay>())
        #expect(!locked.isLocked && !hidden.isInVault && days == 0)
        none.showsOpenedNotice = false
        #expect(!none.openWhatNoPatternGuards(in: context) && !none.showsOpenedNotice)
    }

    @Test func aStraightMoveTakesTheDotsItPasses() {
        #expect(Pattern.between(0, 2, grid: 3) == [1])
        #expect(Pattern.between(0, 8, grid: 3) == [4])
        #expect(Pattern.between(0, 5, grid: 3) == [])
        #expect(Pattern.between(0, 24, grid: 5) == [6, 12, 18])
        #expect(Pattern.between(20, 4, grid: 5) == [16, 12, 8])
        #expect(Pattern.between(0, 14, grid: 5) == [7])
        #expect(Pattern.between(3, 0, grid: 4) == [2, 1])
    }
}
