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
        #expect(lock.check([0, 6, 12, 18, 24]) == .gone)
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
        #expect(!lock.isSet && lock.check([0, 1, 2, 5]) == .gone)
        #expect(!PatternLock(keeper: MemoryPatternKeeper(), defaults: defaults, now: { time }).isSet)
    }

    /// Before the first unlock after a restart nothing can be read, so nothing is cleared.
    @Test func nothingIsClearedBeforeTheFirstUnlock() {
        makeLock(at: time).set(Pattern(grid: 3, dots: [0, 1, 2, 5]))
        let early = PatternLock(keeper: MemoryPatternKeeper(), defaults: defaults, now: { time }, protectedDataAvailable: { false })
        #expect(early.isSet)
        #expect(makeLock(at: time).check([0, 1, 2, 5]) == .right)
        // R6: even when the settings can't be read yet, it counts as set until they can.
        let unread = PatternLock(keeper: MemoryPatternKeeper(), defaults: UserDefaults(suiteName: UUID().uuidString)!, now: { time }, protectedDataAvailable: { false })
        #expect(unread.isSet)
    }

    /// R1, R4: with no pattern on this device nothing is opened or changed; Memories says so once per launch.
    @Test func noPatternChangesNothingAndSaysSoOnce() throws {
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
        set.noteIfUnguarded(in: context)
        #expect(!set.showsNoPatternNotice)

        let none = PatternLock(keeper: MemoryPatternKeeper(), defaults: UserDefaults(suiteName: UUID().uuidString)!, now: { time })
        none.noteIfUnguarded(in: context)
        #expect(none.showsNoPatternNotice)
        let days = try context.fetchCount(FetchDescriptor<LockedDay>())
        #expect(locked.isLocked && hidden.isInVault && days == 1, "R1: nothing changed")
        none.showsNoPatternNotice = false
        none.noteIfUnguarded(in: context)
        #expect(!none.showsNoPatternNotice, "once per launch")
    }

    /// S2/R5: the pattern comes from iCloud Keychain later; back in the foreground it guards again, nothing to redo.
    @Test func aPatternThatComesLaterIsPickedUp() {
        let earlier = makeLock(at: time)
        earlier.set(Pattern(grid: 3, dots: [0, 1, 2, 5]))
        let stored = keeper.load()
        let newPhone = MemoryPatternKeeper()
        let phoneDefaults = UserDefaults(suiteName: UUID().uuidString)!
        phoneDefaults.set(true, forKey: "patternKept")
        let lock = PatternLock(keeper: newPhone, defaults: phoneDefaults, now: { time })
        #expect(!lock.isSet)
        newPhone.save(stored)
        lock.refresh()
        #expect(lock.isSet && lock.check([0, 1, 2, 5]) == .right)
    }

    /// S12/R11: turned off on another device while this one runs: no wrong try, no wait; Face ID or the passcode opens.
    @Test func aPatternTurnedOffElsewhereIsGoneNotWrong() {
        let lock = makeLock(at: time)
        lock.set(Pattern(grid: 3, dots: [0, 1, 2, 5]))
        for _ in 0..<3 { _ = lock.check([0, 1, 2, 3]) }
        keeper.save(nil)
        for _ in 0..<10 { #expect(lock.check([0, 1, 2, 5]) == .gone) }
        #expect(!lock.isSet && lock.waitUntil == nil)
    }

    /// R6 in a running app: a Keychain that can't be read for a moment isn't "gone" and counts no wrong try.
    @Test func anUnreadableKeychainCountsNoTry() {
        let lock = makeLock(at: time)
        lock.set(Pattern(grid: 3, dots: [0, 1, 2, 5]))
        keeper.unreadable = true
        for _ in 0..<10 { #expect(lock.check([0, 1, 2, 5]) == .wrong) }
        #expect(lock.isSet && lock.waitUntil == nil)
        keeper.unreadable = false
        #expect(lock.check([0, 1, 2, 5]) == .right)
    }

    /// R6: coming forward before the first unlock (nothing readable) keeps the pattern as set.
    @Test func aRefreshBeforeTheFirstUnlockKeepsThePattern() {
        var readable = true
        let lock = PatternLock(keeper: keeper, defaults: defaults, now: { self.time }, protectedDataAvailable: { readable })
        lock.set(Pattern(grid: 3, dots: [0, 1, 2, 5]))
        readable = false
        keeper.unreadable = true
        lock.refresh()
        #expect(lock.isSet)
    }

    /// R11: the pattern turned off elsewhere during a wait ends the wait at the pad's next tick.
    @Test func aWaitEndsWhenThePatternGoes() {
        let lock = makeLock(at: time)
        lock.set(Pattern(grid: 3, dots: [0, 1, 2, 5]))
        for _ in 0..<5 { _ = lock.check([0, 1, 2, 3]) }
        #expect(lock.waitUntil != nil)
        keeper.save(nil)
        lock.waitEnded()
        #expect(!lock.isSet && lock.waitUntil == nil)
    }

    /// R5: a pattern that came from iCloud Keychain while a first one was being drawn stays.
    @Test func aFirstPatternDoesntReplaceOneThatCame() {
        let lock = makeLock(at: time)
        #expect(!lock.isSet)
        let other = PatternLock(keeper: keeper, defaults: UserDefaults(suiteName: UUID().uuidString)!, now: { self.time })
        other.set(Pattern(grid: 3, dots: [0, 1, 2, 5]))
        #expect(!lock.setFirst(Pattern(grid: 3, dots: [6, 7, 8, 5])))
        #expect(lock.isSet && lock.check([0, 1, 2, 5]) == .right)
    }

    /// R1, R6: on a new iPhone (no kept mark yet) a pattern in the Keychain that can't be read for a moment counts
    /// as set; a failed read keeps the pad at the pattern's grid.
    @Test func anUnreadablePatternOnANewIPhoneCountsAsSet() {
        let other = PatternLock(keeper: keeper, defaults: UserDefaults(suiteName: UUID().uuidString)!, now: { self.time })
        other.set(Pattern(grid: 4, dots: [0, 1, 2, 3]))
        keeper.unreadable = true
        let lock = makeLock(at: time)
        #expect(lock.isSet)
        keeper.unreadable = false
        lock.refresh()
        #expect(lock.grid == 4)
        keeper.unreadable = true
        lock.refresh()
        #expect(lock.isSet && lock.grid == 4)
    }

    /// S7/R8: Delete All keeps the pattern (theirs on every device) and drops this device's wrong tries.
    @Test func deleteAllKeepsThePattern() {
        let lock = makeLock(at: time)
        lock.set(Pattern(grid: 3, dots: [0, 1, 2, 5]))
        for _ in 0..<6 { _ = lock.check([0, 1, 2, 3]) }
        lock.forgetTries()
        #expect(lock.isSet && lock.waitUntil == nil && lock.check([0, 1, 2, 5]) == .right)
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
