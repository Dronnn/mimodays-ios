@testable import AppFeature
import Core
import Foundation
import Persistence
import SwiftData
import Testing
import TestSupport

/// N14.6 FO04: a Focus with Pause surprises skips the surprises inside it, not moves them; a day whose surprises all
/// fell inside gets one after it ends.
@MainActor
struct FocusFilterTests {
    private let container = try! TestStore.container()
    private let notifications = FakeNotificationScheduler()
    private let clock = TestDateProvider()
    private let schedule = SurpriseSchedule()
    private let defaults = UserDefaults(suiteName: "FocusFilterTests-\(UUID().uuidString)")!
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()

    init() {
        container.mainContext.insert(schedule)
    }

    private var context: ModelContext { container.mainContext }

    private func date(_ string: String) -> Date {
        let parts = string.split(whereSeparator: { "- :".contains($0) }).map { Int($0)! }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4]))!
    }

    private func coordinator() -> SurpriseCoordinator {
        let calendar = calendar
        return SurpriseCoordinator(
            context: context, notifications: notifications, permissions: PresetPermissionService(status: .granted),
            clock: clock, calendar: { calendar }, generator: SeededRandomNumberGenerator(seed: 1), defaults: defaults
        )
    }

    @discardableResult
    private func surprise(at time: String) -> SurprisePrompt {
        let id = UUID()
        let planned = date(time)
        let prompt = SurprisePrompt(id: id, plannedAt: planned, expiresAt: planned.addingTimeInterval(15 * 60), notificationRequestID: id.uuidString)
        context.insert(prompt)
        try! context.save()
        return prompt
    }

    private func todays(_ day: String) -> [SurprisePrompt] {
        let start = date("\(day) 00:00")
        let end = start.addingTimeInterval(86_400)
        return (try! context.fetch(FetchDescriptor<SurprisePrompt>(sortBy: [SortDescriptor(\.plannedAt)]))).filter { $0.plannedAt >= start && $0.plannedAt < end }
    }

    @Test func insideTheFocusIOSHasNoneAndTodaySaysSo() async {
        let prompt = surprise(at: "2026-11-11 10:00")
        clock.set(date("2026-11-11 09:00"))
        let coordinator = coordinator()
        await coordinator.refresh()
        #expect(await notifications.pending().contains { $0.id == prompt.notificationRequestID })
        await coordinator.focusChanged(isOn: true)
        #expect(await notifications.pending().isEmpty, "nothing comes while the Focus is on, on any day")
        #expect(await coordinator.todayStatus(latestCapture: nil).status == .focus)
        // Its time inside the Focus: never shown, so not ready.
        clock.set(date("2026-11-11 10:05"))
        #expect(await coordinator.todayStatus(latestCapture: nil).status == .focus)
    }

    @Test func aDayWithOnlySkippedOnesGetsOneAfter() async {
        let prompt = surprise(at: "2026-11-11 10:00")
        clock.set(date("2026-11-11 09:00"))
        let coordinator = coordinator()
        await coordinator.focusChanged(isOn: true)
        clock.set(date("2026-11-11 10:20"))
        await coordinator.focusChanged(isOn: false)
        #expect(prompt.outcome == .dismissed, "skipped, not moved")
        let after = todays("2026-11-11").filter { $0.outcome == .pending }
        #expect(after.map(\.plannedAt) == [date("2026-11-11 10:50")])
        #expect(await notifications.pending().contains { $0.id == after.first?.notificationRequestID })
        #expect(await coordinator.todayStatus(latestCapture: nil).status == .onItsWay)
        // A second end changes nothing.
        await coordinator.focusChanged(isOn: false)
        #expect(todays("2026-11-11").count(where: { $0.outcome == .pending }) == 1)
    }

    @Test func aDayThatHadOneGetsNoMore() async {
        schedule.frequency = .twiceADay
        let before = surprise(at: "2026-11-11 08:00")
        let inside = surprise(at: "2026-11-11 10:00")
        clock.set(date("2026-11-11 08:30"))
        let coordinator = coordinator()
        await coordinator.focusChanged(isOn: true)
        clock.set(date("2026-11-11 11:00"))
        await coordinator.focusChanged(isOn: false)
        #expect(before.outcome == .expired)
        #expect(inside.outcome == .dismissed)
        #expect(todays("2026-11-11").allSatisfy { $0.outcome != .pending })
    }

    @Test func oneLaterThatDayStillComes() async {
        schedule.frequency = .twiceADay
        let inside = surprise(at: "2026-11-11 10:00")
        let later = surprise(at: "2026-11-11 15:00")
        clock.set(date("2026-11-11 09:00"))
        let coordinator = coordinator()
        await coordinator.focusChanged(isOn: true)
        #expect(await !notifications.pending().contains { $0.id == later.notificationRequestID })
        clock.set(date("2026-11-11 11:00"))
        await coordinator.focusChanged(isOn: false)
        #expect(inside.outcome == .dismissed)
        #expect(todays("2026-11-11").filter { $0.outcome == .pending }.map(\.id) == [later.id])
        #expect(await notifications.pending().contains { $0.id == later.notificationRequestID })
    }

    @Test func noTimeLeftInTheHoursNoneAfter() async {
        schedule.latestMinute = 21 * 60
        let prompt = surprise(at: "2026-11-11 20:40")
        clock.set(date("2026-11-11 20:00"))
        let coordinator = coordinator()
        await coordinator.focusChanged(isOn: true)
        clock.set(date("2026-11-11 20:50"))
        await coordinator.focusChanged(isOn: false)
        #expect(prompt.outcome == .dismissed)
        #expect(todays("2026-11-11").allSatisfy { $0.outcome != .pending })
    }

    /// The app checks with iOS on every opening: the Focus keeps its start, and an end with none on does nothing.
    @Test func theSameStateAgainChangesNothing() async {
        clock.set(date("2026-11-11 09:00"))
        let coordinator = coordinator()
        await coordinator.focusChanged(isOn: false)
        #expect(coordinator.focusSince == nil)
        await coordinator.focusChanged(isOn: true)
        clock.set(date("2026-11-11 09:30"))
        await coordinator.focusChanged(isOn: true)
        #expect(coordinator.focusSince == date("2026-11-11 09:00"))
    }

    @Test func sendASurpriseNowStillComes() async {
        clock.set(date("2026-11-11 09:00"))
        let coordinator = coordinator()
        await coordinator.focusChanged(isOn: true)
        #expect(await coordinator.sendNow())
        #expect(await notifications.pending().map(\.id).allSatisfy { $0.hasPrefix(SurpriseCoordinator.sendNowPrefix) })
    }

    @Test func aPauseSaysPauseAndDeleteAllForgetsTheFocus() async {
        clock.set(date("2026-11-11 09:00"))
        let coordinator = coordinator()
        await coordinator.focusChanged(isOn: true)
        await coordinator.pause(.today)
        #expect(await coordinator.todayStatus(latestCapture: nil).status == .paused(until: date("2026-11-12 00:00")))
        coordinator.resetSettings()
        #expect(coordinator.focusSince == nil)
    }
}
