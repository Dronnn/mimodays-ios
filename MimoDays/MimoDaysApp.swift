import AppFeature
import Core
import SwiftUI
import UIKit

@main
struct MimoDaysApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    private let configuration = LaunchConfiguration()
    /// Nil when the store can't be opened: the launch offers a way back instead of crashing.
    private let dependencies: AppDependencies?

    init() {
        if configuration.isUITesting {
            UIView.setAnimationsEnabled(false)
        }
        dependencies = try? AppDependencies(configuration: configuration)
    }

    var body: some Scene {
        WindowGroup {
            AppLaunchView(configuration: configuration, opened: dependencies)
        }
        // N14.6: a Focus that ended while iOS couldn't tell the app.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, !configuration.isUITesting { Task { await PauseSurprisesFocusFilter.checkWithIOS() } }
        }
        // rev-app 10: iOS wakes the app now and then, and the surprise plan reaches ahead without it being opened.
        .backgroundTask(.appRefresh(SurpriseBackgroundRefresh.identifier)) { [dependencies] in
            await dependencies?.refreshSurprisesInBackground()
        }
    }
}

/// Reports the orientations the app allows right now: upright only while capturing (C.3).
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_: UIApplication, supportedInterfaceOrientationsFor _: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationLock.mask
    }
}
