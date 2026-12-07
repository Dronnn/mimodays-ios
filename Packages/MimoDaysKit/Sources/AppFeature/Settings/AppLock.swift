import Foundation
import LocalAuthentication
import Observation
import SwiftData

/// S05 App Lock: MimoDays asks for Face ID (or the passcode) at launch and after being away for the chosen time.
@MainActor
@Observable
final class AppLock {
    /// What unlocks this iPhone, for the words on the switch and the lock screen.
    enum Biometry: Sendable {
        case faceID
        case touchID
        case opticID
        case passcode

        static var current: Biometry {
            let context = LAContext()
            _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
            switch context.biometryType {
            case .faceID: return .faceID
            case .touchID: return .touchID
            case .opticID: return .opticID
            default: return .passcode
            }
        }
    }

    /// Asks the owner to prove it's them; true when they did.
    typealias Authenticate = @MainActor (_ reason: String) async -> Bool

    let biometry: Biometry
    /// True while MimoDays is covered by the lock screen.
    private(set) var isLocked: Bool
    /// True while MimoDays is in the background with App Lock on, whatever the delay: the app switcher's picture
    /// shows the cover, not a memory, even once the delay has passed.
    private(set) var isCovered = false
    /// True while Face ID (or the passcode sheet) is up.
    private(set) var isAuthenticating = false
    /// N27 PL04: Face ID is done (or not asked) and the lock screen waits for the pattern.
    private(set) var waitsForPattern = false

    /// N27: the pattern, for "Pattern" and "Face ID, then pattern".
    @ObservationIgnored let pattern: PatternLock?
    /// N27: locked moments opened since MimoDays came forward.
    @ObservationIgnored let session = LockSession()
    @ObservationIgnored private let settings: @MainActor () -> PrivacySettings
    @ObservationIgnored private let authenticate: Authenticate
    /// The same, but an iPhone with no passcode lets the person in (R2): for what nothing stronger guards.
    @ObservationIgnored private let authenticateOrNoPasscode: Authenticate
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var leftAt: Date?
    /// Set at launch and on leaving; Face ID's own sheet also makes the app inactive, and coming back from it mustn't ask again.
    @ObservationIgnored private var asksOnActive = true

    init(
        settings: @escaping @MainActor () -> PrivacySettings,
        pattern: PatternLock? = nil,
        biometry: Biometry = .current,
        authenticate: @escaping Authenticate = { await AppLock.deviceOwner($0) },
        authenticateOrNoPasscode: Authenticate? = nil,
        now: @escaping () -> Date = AppLock.uptime
    ) {
        self.settings = settings
        self.pattern = pattern
        self.biometry = biometry
        self.authenticate = authenticate
        self.authenticateOrNoPasscode = authenticateOrNoPasscode ?? authenticate
        self.now = now
        isLocked = settings().appLock
    }

    var isEnabled: Bool { settings().appLock }

    /// What opens the app now. A pattern that's gone (turned off) leaves Face ID.
    var unlockWith: PrivacySettings.UnlockMethod {
        pattern?.isSet == true ? settings().unlockWith : .faceID
    }

    /// Locked, or about to be: back after the timeout, before `didBecomeActive` ran (a notification tap comes first).
    var isLockedOrDue: Bool {
        guard !isLocked else { return true }
        guard isEnabled, let leftAt else { return false }
        return now().timeIntervalSince(leftAt) >= settings().lockAfter.seconds
    }

    /// MimoDays went to the background. "Leaving the app" covers it at once, so the app switcher shows nothing.
    func didEnterBackground() {
        // Locked moments close whatever App Lock does.
        session.close()
        guard isEnabled else { return }
        leftAt = now()
        asksOnActive = true
        isCovered = true
        if settings().lockAfter == .immediately { lock() }
    }

    /// Back from the background: away long enough, it locks and asks straight away.
    func didBecomeActive() async {
        guard isEnabled else {
            isLocked = false
            waitsForPattern = false
            isCovered = false
            return
        }
        if let leftAt, now().timeIntervalSince(leftAt) >= settings().lockAfter.seconds { lock() }
        leftAt = nil
        isCovered = false
        // After a failed Face ID the lock screen's button asks again.
        guard asksOnActive else { return }
        asksOnActive = false
        await unlock()
    }

    /// The lock screen's button, and the first ask at launch.
    /// With the pattern, Face ID (when asked for) leads to the pad rather than into the app.
    func unlock() async {
        guard isLocked, !isAuthenticating, !waitsForPattern else { return }
        if unlockWith.usesFaceID {
            guard await confirm(String(appLocalized: "Unlock MimoDays", bundle: .module, comment: "Why Face ID is asked for: to open the locked app"), orNoPasscode: true) else { return }
        }
        // Read again: a pattern that came from iCloud Keychain during Face ID is asked for (R5).
        pattern?.refresh()
        if unlockWith.usesPattern {
            waitsForPattern = true
        } else {
            isLocked = false
        }
    }

    /// R11: the pattern went from this device while the lock screen waited for it. "Face ID, then pattern" had Face ID
    /// already: open. "Pattern" alone: Face ID or the passcode now, as with no pattern (R4).
    func patternWent() async {
        guard waitsForPattern, pattern?.isSet != true else { return }
        waitsForPattern = false
        if settings().unlockWith.usesFaceID {
            isLocked = false
        } else {
            await unlock()
        }
    }

    /// N27 PL04: the right pattern was drawn on the lock screen.
    func patternOpened() {
        guard waitsForPattern else { return }
        waitsForPattern = false
        isLocked = false
    }

    private func lock() {
        isLocked = true
        // Face ID again next time, not straight to the pad.
        waitsForPattern = false
    }

    /// Face ID for one thing: turning App Lock on, opening Recently deleted, deleting everything. `orNoPasscode`: for
    /// what no pattern guards (the app, the vault with no pattern here), an iPhone without a passcode lets them in (R2).
    func confirm(_ reason: String, orNoPasscode: Bool = false) async -> Bool {
        guard !isAuthenticating else { return false }
        isAuthenticating = true
        defer { isAuthenticating = false }
        return await (orNoPasscode ? authenticateOrNoPasscode : authenticate)(reason)
    }

    /// R4: with no pattern here, a new one would open what's locked and the vault: Face ID or the passcode first,
    /// as they stand in for the pattern meanwhile. Nothing guarded: no question.
    func confirmsNewPattern(_ pattern: PatternLock?, in context: ModelContext) async -> Bool {
        guard pattern?.isSet != true, PatternLock.guardsAnything(in: context) else { return true }
        return await confirm(String(appLocalized: "Set pattern", bundle: .module, comment: "N27 PL01: the row setting a pattern when there's none"), orNoPasscode: true)
    }

    /// Time that only goes forward, sleep included: setting the iPhone's clock back doesn't shorten the time away.
    nonisolated static func uptime() -> Date {
        Date(timeIntervalSinceReferenceDate: TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000)
    }

    /// Face ID, Touch ID or Optic ID, falling back to the passcode.
    /// `orNoPasscode`: an iPhone with no passcode has nothing stronger to ask, so it lets the person in (R2). Never for
    /// what the pattern guards while it's set.
    static func deviceOwner(_ reason: String, orNoPasscode: Bool = false) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return orNoPasscode && (error as? LAError)?.code == .passcodeNotSet
        }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}

extension AppLock.Biometry {
    /// "Face ID", or "your passcode" on an iPhone without biometrics.
    var name: String {
        switch self {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        case .opticID: "Optic ID"
        case .passcode: String(appLocalized: "your passcode", bundle: .module, comment: "What unlocks the app when the iPhone has no Face ID, as in 'Lock with your passcode'")
        }
    }
}
