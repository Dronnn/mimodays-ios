@testable import Core
import Foundation
import Testing

/// Settings › Appearance › Voice-note language (2026-12-04).
struct TranscriptLanguageTests {
    private func defaults() -> (UserDefaults, String) {
        let suite = "TranscriptLanguageTests-\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    @Test func followsMimoDaysUntilAChoice() {
        let (defaults, suite) = defaults()
        let app = AppLanguage(defaults: defaults, domain: suite, preferred: ["en-US"])
        app.code = "en"
        let voice = TranscriptLanguage(defaults: defaults)
        #expect(voice.code == nil)
        #expect(voice.locales(app: app).map(\.identifier) == ["en", "en"])
    }

    @Test func theChosenLanguageIsTriedFirstAndKept() {
        let (defaults, suite) = defaults()
        let app = AppLanguage(defaults: defaults, domain: suite, preferred: ["en-US"])
        app.code = "en"
        TranscriptLanguage(defaults: defaults).code = "ru"
        let voice = TranscriptLanguage(defaults: defaults)
        #expect(voice.code == "ru")
        #expect(voice.locales(app: app).map(\.identifier) == ["ru", "en", "en"])
        voice.code = nil
        #expect(TranscriptLanguage(defaults: defaults).code == nil)
    }

    @Test func anUnknownLanguageIsIgnored() {
        let (defaults, _) = defaults()
        defaults.set("xx", forKey: TranscriptLanguage.key)
        #expect(TranscriptLanguage(defaults: defaults).code == nil)
        let voice = TranscriptLanguage(defaults: defaults)
        voice.code = "tlh"
        #expect(voice.code == nil)
    }
}
