import SwiftUI
import Testing
import UIKit

/// A small display a screen must fit: every control on it, or in something that scrolls to it.
public struct SmallScreen: Sendable {
    var name: String
    var size: CGSize
    var safeArea: UIEdgeInsets
    var language: String?
    var contentSize: UIContentSizeCategory = .large

    /// iPhone SE (2nd and 3rd generation), the smallest display the app runs on.
    static let se = SmallScreen(name: "iPhone SE", size: CGSize(width: 375, height: 667), safeArea: UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0))
    /// The same phone with Display Zoom on.
    static let zoomed = SmallScreen(name: "iPhone SE zoomed", size: CGSize(width: 320, height: 568), safeArea: UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0))
    /// Its strip at the side takes the taps under it; the home indicator has 40 points where the tab bar is hidden.
    static let duo = SmallScreen(name: "iPhone Duo folded", size: SnapshotDevice.duoOuter.size, safeArea: UIEdgeInsets(top: 0, left: 0, bottom: 40, right: 84))

    func inLanguage(_ language: String) -> SmallScreen { var copy = self; copy.language = language; return copy }
    func atTextSize(_ size: UIContentSizeCategory) -> SmallScreen { var copy = self; copy.contentSize = size; return copy }

    /// German has the longest words.
    public static let all = [se, se.inLanguage("de"), se.atTextSize(.accessibilityExtraLarge), zoomed, duo, duo.inLanguage("de")]
}

/// Lays the view out on each small display and fails for every control that's off the edge with nothing to scroll to it.
/// `sheetHeight`: the view is a sheet of that height.
@MainActor
public func assertFitsSmallScreens(
    _ view: some View, sheetHeight: CGFloat? = nil, testName: String = #function, sourceLocation: SourceLocation = #_sourceLocation
) {
    for var screen in SmallScreen.all {
        if let sheetHeight {
            screen.size.height = min(sheetHeight, screen.size.height)
            screen.safeArea.top = 0
        }
        let controller = screenController(view, language: screen.language, isRightToLeft: false, on: screen)
        for problem in controlsOffTheEdge(of: controller, on: screen, testName: testName) {
            Issue.record("\(testName) on \(screen.name)\(screen.language.map { " (\($0))" } ?? "")\(screen.contentSize == .large ? "" : " (large text)"): \(problem)", sourceLocation: sourceLocation)
        }
    }
}

@MainActor
private func controlsOffTheEdge(of controller: UIViewController, on screen: SmallScreen, testName: String) -> [String] {
    let window = FitWindow(frame: CGRect(origin: .zero, size: screen.size))
    window.insets = screen.safeArea
    window.traitOverrides.preferredContentSizeCategory = screen.contentSize
    window.traitOverrides.horizontalSizeClass = .compact
    window.traitOverrides.verticalSizeClass = .regular
    window.traitOverrides.userInterfaceIdiom = .phone
    window.rootViewController = controller
    window.isHidden = false
    defer { window.isHidden = true; window.rootViewController = nil }
    window.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    window.layoutIfNeeded()

    // What each scroll view can bring on screen, in the window's coordinates.
    let reachable = scrollViews(in: window).map { scroll in
        scroll.convert(CGRect(origin: CGPoint(x: -scroll.adjustedContentInset.left, y: -scroll.adjustedContentInset.top),
                              size: CGSize(width: scroll.contentSize.width + scroll.adjustedContentInset.left + scroll.adjustedContentInset.right,
                                           height: scroll.contentSize.height + scroll.adjustedContentInset.top + scroll.adjustedContentInset.bottom)), to: nil)
            .insetBy(dx: -1, dy: -1)
    }
    let usable = window.bounds.inset(by: UIEdgeInsets(top: 0, left: 0, bottom: 0, right: screen.safeArea.right))
    var problems: [String] = []
    var count = 0
    for element in controls(in: window) {
        let frame = window.convert(element.accessibilityFrame, from: nil)
        guard frame.width > 0, frame.height > 0 else { continue }
        count += 1
        // A tap anywhere that closes what's over the screen.
        let seen = frame.intersection(window.bounds)
        if !seen.isNull, seen.width * seen.height > window.bounds.width * window.bounds.height * 0.75 { continue }
        if isWithinReach(frame, of: usable) || reachable.contains(where: { $0.contains(frame) }) { continue }
        let name = element.accessibilityLabel ?? element.accessibilityValue ?? "a control"
        problems.append("“\(name)” at \(NSCoder.string(for: frame.integral))")
    }
    // SwiftUI doesn't name every control inside a scroll view here, so a page that scrolls down mustn't be wider than it.
    for scroll in scrollViews(in: window) where scroll.contentSize.height > scroll.bounds.height + 1 && scroll.contentSize.width > scroll.bounds.width + 1 {
        problems.append("a scrolling page \(Int(scroll.contentSize.width)) points wide in \(Int(scroll.bounds.width))")
    }
    if ProcessInfo.processInfo.environment["FIT_COUNT"] != nil { print("FIT", count, testName) }
    return problems
}

/// On screen but for a few points of its padding, with a full tap target left: Memories' month tab is drawn from the
/// side edge, and the camera's turned mode names are long.
private func isWithinReach(_ frame: CGRect, of bounds: CGRect) -> Bool {
    let seen = frame.intersection(bounds)
    guard !seen.isNull, frame.width - seen.width <= 12, frame.height - seen.height <= (frame.height > 100 ? 12 : 2) else { return false }
    return seen.width >= min(frame.width, 44) - 1 && seen.height >= min(frame.height, 44) - 2
}

@MainActor
private func scrollViews(in view: UIView) -> [UIScrollView] {
    ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
}

@MainActor
private func controls(in object: NSObject) -> [NSObject] {
    if let view = object as? UIView, view.isHidden || view.alpha < 0.01 { return [] }
    if object.accessibilityElementsHidden { return [] }
    if object is UIControl { return [object] }
    if object.isAccessibilityElement {
        let traits = object.accessibilityTraits
        let isControl = !traits.isDisjoint(with: [.button, .adjustable, .link, .searchField, .keyboardKey]) || object is UITextField || object is UITextView
        return isControl ? [object] : []
    }
    if let elements = object.accessibilityElements, !elements.isEmpty { return elements.compactMap { $0 as? NSObject }.flatMap(controls) }
    let count = object.accessibilityElementCount()
    if count > 0, count != NSNotFound { return (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }.flatMap(controls) }
    return (object as? UIView)?.subviews.flatMap(controls) ?? []
}

/// A window with the display's own safe area, whatever simulator the tests run on.
private final class FitWindow: UIWindow {
    var insets: UIEdgeInsets = .zero
    override var safeAreaInsets: UIEdgeInsets { insets }
}
