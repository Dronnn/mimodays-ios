import Foundation
import Observation
import os

/// Settings › Appearance › Voice-note language (Andrew, 2026-12-04: the iPhone and MimoDays in English, the voice
/// in Russian). Nil follows MimoDays' own language, as before.
@Observable
public final class TranscriptLanguage: @unchecked Sendable {
    public static let shared = TranscriptLanguage(defaults: .standard)

    static let key = "transcriptLanguage"
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let state: OSAllocatedUnfairLock<String?>

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        state = OSAllocatedUnfairLock(initialState: defaults.string(forKey: Self.key).flatMap(Self.known))
    }

    /// A language from `AppLanguage.supported`, or nil for MimoDays' own.
    public var code: String? {
        get {
            access(keyPath: \.code)
            return state.withLock { $0 }
        }
        set {
            let code = newValue.flatMap(Self.known)
            // Stored under the lock, so two quick choices are kept in the order they were made.
            withMutation(keyPath: \.code) {
                state.withLockUnchecked { [defaults] in
                    $0 = code
                    defaults.set(code, forKey: Self.key)
                }
            }
        }
    }

    /// The languages to try, in order: the one chosen here, then MimoDays' own, then the iPhone's.
    public func locales(app: AppLanguage = .shared) -> [Locale] {
        (code.map { [Locale(identifier: $0)] } ?? []) + [app.locale, Locale(identifier: app.systemCode)]
    }

    private static func known(_ code: String) -> String? {
        AppLanguage.supported.contains(code) ? code : nil
    }
}
