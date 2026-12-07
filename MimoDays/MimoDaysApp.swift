import AppFeature
import AppIntents
import Core
import SwiftUI
import UIKit

@main
struct MimoDaysApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let configuration = LaunchConfiguration()
    /// Nil when the store can't be opened: the launch offers a way back instead of crashing.
    private let dependencies: AppDependencies?

    init() {
        if configuration.isUITesting {
            UIView.setAnimationsEnabled(false)
        }
        dependencies = try? AppDependencies(configuration: configuration)
        if configuration.isUITesting, configuration.measuresCPU { CPUProbe.install() }
    }

    var body: some Scene {
        WindowGroup {
            AppLaunchView(configuration: configuration, opened: dependencies)
                // N14.6: a Focus that ended while iOS couldn't tell the app. Not the scene phase here: read in the App,
                // it rebuilt the whole window over and over on a new install (onboarding saving each time, 110% CPU).
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                    if !configuration.isUITesting { Task { await PauseSurprisesFocusFilter.checkWithIOS() } }
                }
                // P6.1: the Lock Screen camera opens with the camera settings as the app leaves them.
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                    guard !configuration.isUITesting else { return }
                    let context = CaptureMomentContext(cameraSettings: LockScreenCameraContext.cameraSettings())
                    Task { try? await CaptureMomentIntent.updateAppContext(context) }
                }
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
