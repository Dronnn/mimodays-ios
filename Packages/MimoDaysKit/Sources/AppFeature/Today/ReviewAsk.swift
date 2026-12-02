import Foundation

/// N15: when Today may ask for a rating with the system's own prompt (guideline 5.6.1: no prompt of our own; iOS shows
/// it at most three times a year and may skip any ask). At a milestone, once each: the 5th surprise caught, the first
/// movie exported, the 20th moment. Not in the first two days, at most once per app version.
struct ReviewAsk {
    enum Milestone: String, CaseIterable {
        case fifthSurprise, firstMovie, twentiethMoment
    }

    struct Counts: Equatable {
        var surprises = 0
        var movies = 0
        var moments = 0
    }

    static let firstSeenKey = "reviewAskFirstSeen"
    static let askedKey = "reviewAskMilestones"
    static let versionKey = "reviewAskVersion"
    static let wait: TimeInterval = 2 * 86_400

    var defaults: UserDefaults = .standard
    var version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    /// The milestone to ask at now, if any. The first call starts the two days. Counted only when it may ask.
    func due(_ counts: @autoclosure () -> Counts, now: Date) -> Milestone? {
        guard let firstSeen = defaults.object(forKey: Self.firstSeenKey) as? Date else {
            defaults.set(now, forKey: Self.firstSeenKey)
            return nil
        }
        guard now.timeIntervalSince(firstSeen) >= Self.wait, defaults.string(forKey: Self.versionKey) != version else { return nil }
        let asked = Set(defaults.stringArray(forKey: Self.askedKey) ?? [])
        let open = Milestone.allCases.filter { !asked.contains($0.rawValue) }
        guard !open.isEmpty else { return nil }
        let counts = counts()
        return open.first { Self.reached($0, counts) }
    }

    /// Asked: that milestone, and this version, are done. False, and nothing changes, when this version or that milestone
    /// was asked already (another iPad window got there first). Main actor only, so two windows can't both claim it.
    @MainActor
    func claim(_ milestone: Milestone) -> Bool {
        let asked = defaults.stringArray(forKey: Self.askedKey) ?? []
        guard defaults.string(forKey: Self.versionKey) != version, !asked.contains(milestone.rawValue) else { return false }
        defaults.set(asked + [milestone.rawValue], forKey: Self.askedKey)
        defaults.set(version, forKey: Self.versionKey)
        return true
    }

    private static func reached(_ milestone: Milestone, _ counts: Counts) -> Bool {
        switch milestone {
        case .fifthSurprise: counts.surprises >= 5
        case .firstMovie: counts.movies >= 1
        case .twentiethMoment: counts.moments >= 20
        }
    }
}
