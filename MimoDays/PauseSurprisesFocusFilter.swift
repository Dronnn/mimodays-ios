import AppFeature
import AppIntents

/// N14.6 FO02: iOS Settings › Focus › a Focus › Add Filter › MimoDays. While that Focus is on, surprises stay quiet.
/// iOS runs it as the Focus begins and again, with the default values, as it ends.
struct PauseSurprisesFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Pause surprises"
    static let description: IntentDescription? = IntentDescription("Surprises stay quiet while this Focus is on.")

    /// Off by default: that's how iOS says the Focus ended. A new filter is suggested with it on.
    @Parameter(title: "Pause surprises", default: false)
    var pausesSurprises: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: pausesSurprises ? "Surprises paused" : "Surprises as usual")
    }

    static func suggestedFocusFilters(for context: FocusFilterSuggestionContext) async -> [PauseSurprisesFocusFilter] {
        var filter = PauseSurprisesFocusFilter()
        filter.pausesSurprises = true
        return [filter]
    }

    /// What iOS has now, on every opening: an end that never reached the app (the filter removed while its Focus
    /// was on) doesn't keep surprises quiet for good. Nothing when iOS can't say.
    @MainActor
    static func checkWithIOS() async {
        guard let filter = try? await current else { return }
        await SurpriseFocus.set(isOn: filter.pausesSurprises)
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        await SurpriseFocus.set(isOn: pausesSurprises)
        return .result()
    }
}
