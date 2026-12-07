import Core
import DesignSystem
import Foundation
import Observation
import Persistence
import SwiftUI

public enum MainTab: String, CaseIterable, Hashable, Sendable {
    case today
    case memories
    case map
    case movies

    var title: LocalizedStringResource {
        switch self {
        case .today: LocalizedStringResource("Today", bundle: .atURL(Bundle.module.bundleURL))
        case .memories: LocalizedStringResource("Memories", bundle: .atURL(Bundle.module.bundleURL))
        case .map: LocalizedStringResource("Map", bundle: .atURL(Bundle.module.bundleURL))
        case .movies: LocalizedStringResource("Movies", bundle: .atURL(Bundle.module.bundleURL))
        }
    }

    var icon: Icon {
        switch self {
        case .today: .tabToday
        case .memories: .tabMemories
        case .map: .tabMap
        case .movies: .tabMovies
        }
    }
}

/// Where the app can be sent from outside: a notification, a link, or a UI test.
public enum Route: Equatable, Sendable {
    case tab(MainTab)
    case settings
    /// N16: Settings › Donations, from Leave a tip.
    case donations
    /// Opens the camera. `promptID` is set when answering a surprise.
    case capture(promptID: UUID?)
    /// P8.8 "Capture this again": a plain camera whose moment links to this one.
    case captureAgain(UUID)
    /// Starts a movie (F02) on Movies, from a source chosen elsewhere when there is one (a place, a selection).
    case newMovie(MovieSourceRule?)
    /// P8.11: Write a moment on Today, the one left unfinished when there is one.
    case write
    /// P3c §W7: Log a mood on Today, a new one each time.
    case logMood
    /// P2.3 §X1: a voice note as a moment of its own on Today, a new one each time.
    case recordVoice
    /// P8.2 Random memory: its Memory Card.
    case memory(UUID)
    /// P8.2 On this day.
    case onThisDay
}

/// A screen pushed on Movies (F06, F11, F15).
enum MovieRoute: Hashable {
    /// F06-F09.
    case editor(UUID)
    /// F15.
    case movie(UUID)
    /// F11-F14.
    case export(UUID)
}

/// A movie wizard to show, maybe with its source already chosen.
public struct NewMovieRequest: Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var source: MovieSourceRule?
}

/// What the camera was opened for.
/// P8.11: one Write a moment sheet.
public struct WriteRequest: Equatable, Identifiable, Sendable {
    public var id = UUID()
    /// P8.12 DD05: a Journaling Suggestion's writing prompt, as the hint.
    public var prompt: String?
    /// P3c §W7: Log a mood instead of Write a moment.
    public var logsMood = false
    /// P2.3 §X1: a voice moment instead of Write a moment.
    public var recordsVoice = false
}

public struct CaptureRequest: Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var promptID: UUID?
    /// P8.8: the moment this captures again.
    public var repeatOf: UUID?

    /// N14.2: opened from a surprise or a control (the Lock Screen, Control Center, Siri, the Action button), so the
    /// camera may start by itself; not from the app's own buttons.
    public var mayStartByItself = false

    public var isSurprise: Bool { promptID != nil }

    public static func == (lhs: CaptureRequest, rhs: CaptureRequest) -> Bool { lhs.promptID == rhs.promptID && lhs.repeatOf == rhs.repeatOf }
}

/// Navigation state for the whole app. Views read it; routes come in through `open(_:)`.
@MainActor
@Observable
public final class AppRouter {
    public var selectedTab: MainTab
    public var isSettingsPresented = false
    /// Settings opens on Donations (N16 Leave a tip). Every way into Settings sets it.
    var settingsOpensDonations = false
    /// The camera, then Review. A route that comes while it's up waits until it closes (Andrew, 2026-11-19): a Review
    /// left behind would go on saving and writing while its draft opened again.
    public var capture: CaptureRequest?

    /// P8.11: Write a moment is up.
    public var writing: WriteRequest?
    /// P8.12: Today's menu offers Journaling Suggestions (iPhone, iPadOS 26; a stand-in in UI tests).
    var offersJournaling = false
    /// P8.12 DD03: Apple's Journaling Suggestions picker is up.
    var isPickingJournaling = false

    /// The camera's cover (or Write a moment) is gone: what came while it was up opens now. Not before: a cover still
    /// on its way out would take the new one with it.
    public func captureDismissed() {
        guard capture == nil, writing == nil else { return }
        // A surprise tapped meanwhile comes first, if it can still be answered (P2.0).
        if let surprise = heldSurprise {
            heldSurprise = nil
            if isAnswerable(surprise) {
                held = nil
                open(.capture(promptID: surprise))
                return
            }
        }
        guard let held else { return }
        self.held = nil
        open(held)
    }
    /// A route waiting for the camera to close; a later one takes its place.
    var held: Route?
    /// A surprise tapped while the camera was up; the latest one wins.
    var heldSurprise: UUID?
    /// Opens a held surprise's prompt; false when it can't be answered any more (expired, caught, gone).
    var isAnswerable: (UUID) -> Bool = { _ in false }
    public var newMovie: NewMovieRequest?
    /// What's pushed on Movies.
    var moviesPath: [MovieRoute] = []
    /// What's pushed on Today (the camera's last capture opens there).
    var todayPath = NavigationPath()

    public init(selectedTab: MainTab = .today) {
        self.selectedTab = selectedTab
    }

    public func open(_ route: Route) {
        // Another camera over the open one would start over its capture; it stays as it is.
        if capture != nil {
            if case .capture = route { return }
            if case .captureAgain = route { return }
            held = route
            return
        }
        // The words being written stay: everything waits for them to be saved or discarded.
        if writing != nil {
            if case .write = route { return }
            if case .logMood = route { return }
            if case .recordVoice = route { return }
            held = route
            return
        }
        switch route {
        case let .tab(tab):
            dismissAll()
            selectedTab = tab
        case .settings:
            settingsOpensDonations = false
            isSettingsPresented = true
        case .donations:
            settingsOpensDonations = true
            isSettingsPresented = true
        case let .newMovie(source):
            dismissAll()
            selectedTab = .movies
            moviesPath = []
            newMovie = NewMovieRequest(source: source)
        case let .capture(promptID):
            // A surprise wins over whatever is on screen; Capture lives on Today.
            isSettingsPresented = false
            newMovie = nil
            selectedTab = .today
            capture = CaptureRequest(promptID: promptID, mayStartByItself: promptID != nil || CameraShortcut.isOpening)
        case let .captureAgain(source):
            isSettingsPresented = false
            newMovie = nil
            selectedTab = .today
            capture = CaptureRequest(repeatOf: source)
        case let .memory(id):
            dismissAll()
            selectedTab = .today
            var path = NavigationPath()
            path.append(MemoriesRoute.moment(MomentPager(ids: [id], start: id, origin: .today)))
            todayPath = path
        case .onThisDay:
            dismissAll()
            selectedTab = .today
            var path = NavigationPath()
            path.append(MemoriesRoute.onThisDay)
            todayPath = path
        case .write:
            isSettingsPresented = false
            newMovie = nil
            selectedTab = .today
            writing = WriteRequest()
        case .logMood:
            isSettingsPresented = false
            newMovie = nil
            selectedTab = .today
            writing = WriteRequest(logsMood: true)
        case .recordVoice:
            isSettingsPresented = false
            newMovie = nil
            selectedTab = .today
            writing = WriteRequest(recordsVoice: true)
        }
    }

    public func dismissAll() {
        isSettingsPresented = false
        capture = nil
        newMovie = nil
    }

    // MARK: Parsing

    public static let urlScheme = "mimodays"
    /// Key in a surprise notification's `userInfo`.
    public static let promptIDKey = SurpriseNotification.promptIDKey

    /// `mimodays://capture?prompt=<uuid>`, `mimodays://settings`, `mimodays://today` (and the other tabs);
    /// the widgets' `mimodays://memory/<uuid>` and `mimodays://onthisday`.
    public static func route(from url: URL) -> Route? {
        guard url.scheme == urlScheme, let host = url.host() else { return nil }
        switch host {
        case "capture":
            let prompt = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "prompt" }?.value
            return .capture(promptID: prompt.flatMap(UUID.init(uuidString:)))
        case "settings":
            return .settings
        case "memory":
            return url.pathComponents.dropFirst().first.flatMap(UUID.init(uuidString:)).map(Route.memory)
        case "onthisday":
            return .onThisDay
        default:
            return MainTab(rawValue: host).map(Route.tab)
        }
    }

    /// A surprise notification opens the camera directly (UX decision 3).
    public nonisolated static func route(fromNotification userInfo: [AnyHashable: Any]) -> Route? {
        guard let value = userInfo[SurpriseNotification.promptIDKey] as? String, let id = UUID(uuidString: value) else { return nil }
        return .capture(promptID: id)
    }
}
