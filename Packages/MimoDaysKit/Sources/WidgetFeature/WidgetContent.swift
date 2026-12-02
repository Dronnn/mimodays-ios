import Foundation

/// P8.2: what each widget shows for a payload, decided apart from drawing so it can be tested.
public enum WidgetContent {
    public enum OnThisDay: Equatable, Sendable {
        /// The gallery, loading, nothing written yet or a day the app hasn't worked out: no memory.
        case placeholder
        case locked
        /// Nothing on this day yet, nor anything from before.
        case empty
        case memory(WidgetPayload.Day)
        /// Nothing on this day in earlier years: a moment from before, so nobody waits a year (Andrew, 2026-12-02).
        /// `today` for saying how long ago.
        case before(WidgetPayload.Memory, today: Int)
    }

    public enum Random: Equatable, Sendable {
        case placeholder
        case locked
        /// No memories yet.
        case empty
        /// `canSwap`: Another shows only with more than one to choose from.
        case memory(WidgetPayload.Memory, canSwap: Bool)
    }

    /// `hour` turns the moment from before: another one each hour, the same one all through it.
    public static func onThisDay(_ payload: WidgetPayload?, today: Int, hour: Int = 0) -> OnThisDay {
        guard let payload else { return .placeholder }
        if payload.isLocked { return .locked }
        guard (payload.firstDay...payload.lastDay).contains(today) else { return .placeholder }
        if let day = payload.onThisDay.first(where: { $0.today == today }) { return .memory(day) }
        let earlier = payload.random.filter { $0.day < today }
        guard !earlier.isEmpty else { return .empty }
        return .before(earlier[(today % 1_000 * 24 + hour) % earlier.count], today: today)
    }

    /// N14.4 LS01 rectangular: this month's moments.
    public enum ThisMonth: Equatable, Sendable {
        case placeholder
        case locked
        case moments(Int)
    }

    public static func thisMonth(_ payload: WidgetPayload?, today: Int) -> ThisMonth {
        guard let payload else { return .placeholder }
        if payload.isLocked { return .locked }
        return .moments(payload.month == today / 100 ? payload.monthMoments : 0)
    }

    /// N14.4 LS01 inline: the date, then On this day, or else a moment from before (Andrew, 2026-12-02).
    public enum Inline: Equatable, Sendable {
        /// Locked, nothing yet, or a day the app hasn't worked out: the date alone, as iOS writes it.
        case date
        case onThisDay(count: Int)
        case before(WidgetPayload.Memory, today: Int)
    }

    public static func inline(_ payload: WidgetPayload?, today: Int, hour: Int) -> Inline {
        switch onThisDay(payload, today: today, hour: hour) {
        case let .memory(day): .onThisDay(count: day.count)
        case let .before(memory, today): .before(memory, today: today)
        case .placeholder, .locked, .empty: .date
        }
    }

    public static func random(_ payload: WidgetPayload?, pick: UUID?) -> Random {
        guard let payload else { return .placeholder }
        if payload.isLocked { return .locked }
        guard let first = payload.random.first else { return .empty }
        let memory = payload.random.first { $0.id == pick } ?? first
        return .memory(memory, canSwap: payload.random.count > 1)
    }

    /// Another: any other memory of the pool, never the one on show.
    public static func another(after current: UUID?, in pool: [WidgetPayload.Memory], using generator: inout some RandomNumberGenerator) -> UUID? {
        let others = pool.filter { $0.id != current }
        return (others.randomElement(using: &generator) ?? pool.first)?.id
    }

    /// yyyymmdd for a date in `calendar`'s zone.
    /// Day keys are Gregorian, as the app's `localDay`, whatever calendar the phone shows (Buddhist, Japanese...).
    private static func gregorian(_ calendar: Calendar) -> Calendar {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian
    }

    public static func dayKey(_ date: Date, calendar: Calendar) -> Int {
        let parts = gregorian(calendar).dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
    }

    /// Noon of a yyyymmdd day, for formatting it.
    public static func date(ofDay key: Int, calendar: Calendar) -> Date {
        let parts = DateComponents(year: key / 10_000, month: key / 100 % 100, day: key % 100, hour: 12)
        return gregorian(calendar).date(from: parts) ?? Date(timeIntervalSince1970: 0)
    }
}
