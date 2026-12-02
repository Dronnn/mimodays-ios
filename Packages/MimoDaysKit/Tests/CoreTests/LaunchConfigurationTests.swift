import Core
import Foundation
import Testing

struct LaunchConfigurationTests {
    @Test func defaultsToNormalLaunch() {
        let configuration = LaunchConfiguration(arguments: ["MimoDays"])
        #expect(configuration == LaunchConfiguration(isUITesting: false))
    }

    @Test func readsEveryFlag() {
        let configuration = LaunchConfiguration(arguments: [
            "MimoDays", "-ui-testing", "-skip-onboarding", "-fake-camera", "-seed", "populated", "-permissions", "denied",
            "-surprise-tap", "expired", "-demo-footage", "/clips", "-open-url", "mimodays://map",
        ])
        #expect(configuration == LaunchConfiguration(
            isUITesting: true, skipsOnboarding: true, usesFakeCamera: true, seed: .populated, permissions: .denied,
            surpriseTap: .expired, demoFootage: URL(filePath: "/clips", directoryHint: .isDirectory),
            openURL: URL(string: "mimodays://map")
        ))
    }

    @Test func footageAndLinkRoundTrip() {
        let configuration = LaunchConfiguration(
            isUITesting: true, demoFootage: URL(filePath: "/Users/me/clips", directoryHint: .isDirectory),
            openURL: URL(string: "mimodays://capture?prompt=6F1C2B3A-0000-4000-8000-000000000001"), measuresCPU: true
        )
        #expect(LaunchConfiguration(arguments: ["MimoDays"] + configuration.arguments) == configuration)
    }

    @Test(arguments: [["-seed"], ["-seed", "unknown"]])
    func ignoresMissingOrUnknownSeed(_ tail: [String]) {
        #expect(LaunchConfiguration(arguments: ["MimoDays"] + tail).seed == nil)
    }

    @Test(arguments: [["-permissions"], ["-permissions", "maybe"]])
    func ignoresMissingOrUnknownPermissions(_ tail: [String]) {
        #expect(LaunchConfiguration(arguments: ["MimoDays"] + tail).permissions == nil)
    }

    @Test(arguments: [["-surprise-tap"], ["-surprise-tap", "soon"]])
    func ignoresMissingOrUnknownSurpriseTap(_ tail: [String]) {
        #expect(LaunchConfiguration(arguments: ["MimoDays"] + tail).surpriseTap == nil)
    }

    @Test(arguments: LaunchConfiguration.Seed.allCases, LaunchConfiguration.SurpriseTap.allCases)
    func argumentsRoundTrip(seed: LaunchConfiguration.Seed, tap: LaunchConfiguration.SurpriseTap) {
        let configuration = LaunchConfiguration(
            isUITesting: true, skipsOnboarding: true, seed: seed, permissions: .notDetermined, surpriseTap: tap
        )
        #expect(LaunchConfiguration(arguments: ["MimoDays"] + configuration.arguments) == configuration)
    }
}
