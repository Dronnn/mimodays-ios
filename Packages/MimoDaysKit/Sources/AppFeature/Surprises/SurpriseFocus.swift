import Foundation

/// N14.6: the app's Focus filter (iOS Settings › Focus › a Focus › MimoDays) tells surprises a Focus with Pause
/// surprises began or ended.
public enum SurpriseFocus {
    static let changed = Notification.Name("MimoDays.surpriseFocus")
    @MainActor static var handler: ((Bool) async -> Void)?

    @MainActor
    public static func set(isOn: Bool) async {
        await handler?(isOn)
        NotificationCenter.default.post(name: changed, object: nil)
    }
}
