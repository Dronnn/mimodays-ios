import UIKit

/// P3b: the app's CPU time for the idle CPU tests, under UI tests with `-cpu-probe` only. A 1-pt element in a window
/// of its own answers with "<cpu µs> <clock µs>" when the test reads it; nothing runs in between, so a screen sitting
/// still is measured without the probe.
@MainActor
enum CPUProbe {
    static let identifier = "cpu.probe"
    private static var window: UIWindow?
    private static var observer: (any NSObjectProtocol)?

    static func install() {
        observer = NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { note in
            let scene = note.object as? UIWindowScene
            MainActor.assumeIsolated {
                guard window == nil, let scene else { return }
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
                window.windowLevel = .alert + 1
                window.isUserInteractionEnabled = false
                window.rootViewController = ProbeController()
                window.isHidden = false
                Self.window = window
            }
        }
    }
}

private final class ProbeController: UIViewController {
    override func loadView() {
        view = ProbeView()
    }
}

private final class ProbeView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityIdentifier = CPUProbe.identifier
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var accessibilityValue: String? {
        get {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            let cpu = Int64(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1_000_000 + Int64(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec)
            return "\(cpu) \(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000)"
        }
        set {}
    }
}
