import Core
import DesignSystem
import os
import Persistence
import ShareFeature
import SwiftData
import SwiftUI
import UIKit
import WidgetFeature

/// App shell: four tabs, Settings from the gear on every tab root, Capture on Today.
/// System tab bar on iPhone; floating tab bar / sidebar on iPad.
public struct RootView: View {
    @State private var router: AppRouter
    /// The widgets' next write after a save, once a burst (an import) has settled.
    @State private var widgetRefresh: Task<Void, Never>?
    /// The zone every moment's day was last found right for; nil once something was saved.
    @State private var daysCheckedIn: String?
    /// Set while onboarding runs; nil once it is finished or skipped.
    @State private var onboarding: OnboardingFlow?
    private let permissions: any PermissionService
    private let surprises: SurpriseCoordinator
    private let notificationTaps: SurpriseNotificationHandler
    private let camera: CameraServices
    private let momentSaver: MomentSaver
    /// P3d: Saves from the share extension, waiting in the App Group.
    private let shareInbox: ShareInbox?
    private let memoriesPreferences: MemoriesPreferences
    private let moviePreferences: MoviePreferences
    private let movieExports: MovieExportCenter
    private let shrinks: ShrinkRun
    private let privacyPreferences: PrivacyPreferences
    private let appearancePreferences: AppearancePreferences
    private let appLock: AppLock
    private let eraser: AppEraser
    private let tipStore: any TipStore
    private let celebrations: CelebrationLog?
    @State private var today: TodayModel
    @State private var memories: MemoriesModel
    /// Memories' Mosaic (N28): its own tiles, the main picture and the selfie apart.
    @State private var mosaic: MemoriesModel
    /// N27 PL11: the vault's own Mosaic.
    @State private var vault: MemoriesModel
    /// N27: the vault's window, while it's up.
    @State private var vaultStage: VaultStage?
    /// U40: Mosaic pieces grow into their Memory Card; the stack's destinations need it too.
    @Namespace private var mosaicZoom
    /// C12 toast after a save.
    @State private var showsSavedToast = false
    @State private var savedKind = SavedToast.Kind.today
    /// Off on iPhone Duo's outer display, where the status bar sits on the side.
    @State private var statusBarOnTop = true
    /// The launch route and a draft left by iOS have been opened (once, after App Lock if it's on).
    @State private var resumedLaunch = false
    /// P8.2: a widget's memory was gone or hidden by the time it opened.
    @State private var memoryGone = false
    /// P5.1: Journaling Suggestions' facts that didn't save, offered again.
    @State private var unsavedFacts: [JournalingPick.Fact] = []
    /// A notification tap or link that came while App Lock was on: opened once unlocked.
    @State private var heldRoute: Route?
    /// N14.2: the held camera came from a surprise's or a control's opening, so it may still start by itself.
    @State private var heldRouteMayStart = false
    /// §V17 LL03: over Today, once, for someone who used MimoDays before 1.0.7.
    @State private var showsWhatsNew: Bool
    private let whatsNew: WhatsNewPreferences
    /// P8.12: the suggestion picked in Apple's picker, then the photo's import review.
    @State private var journaling: JournalingModel?
    @State private var journalingNext: JournalingModel.Next?
    @State private var journalingImport: PhotoImportModel?
    private let journalingFixture: LaunchConfiguration.JournalingFixture?
    private let launchRoute: Route?
    @Environment(\.scenePhase) private var scenePhase

    public init(router: AppRouter = AppRouter(), dependencies: AppDependencies) {
        _router = State(initialValue: router)
        router.isAnswerable = { [surprises = dependencies.surprises] in surprises.open(promptID: $0) }
        permissions = dependencies.permissions
        launchRoute = dependencies.launchRoute
        let surprises = dependencies.surprises
        self.surprises = surprises
        notificationTaps = dependencies.notificationTaps
        camera = dependencies.camera
        momentSaver = dependencies.momentSaver
        shareInbox = dependencies.shareInbox
        _today = State(initialValue: TodayModel(
            context: dependencies.modelContainer.mainContext, surprises: surprises, permissions: dependencies.permissions,
            store: dependencies.momentSaver.store, thumbnails: dependencies.thumbnails, reviewAsk: dependencies.reviewAsk,
            tipCard: dependencies.tipCard, celebrations: dependencies.celebrations
        ))
        let memories = MemoriesModel(
            context: dependencies.modelContainer.mainContext, store: dependencies.momentSaver.store, thumbnails: dependencies.thumbnails
        )
        memoriesPreferences = dependencies.memoriesPreferences
        moviePreferences = dependencies.moviePreferences
        movieExports = dependencies.movieExports
        shrinks = dependencies.shrinks
        privacyPreferences = dependencies.privacyPreferences
        appearancePreferences = dependencies.appearancePreferences
        appLock = dependencies.appLock
        eraser = dependencies.eraser
        tipStore = dependencies.tipStore
        celebrations = dependencies.celebrations
        memories.mode = memoriesPreferences.value.opensIn.memoriesMode
        memories.newestFirst = memoriesPreferences.value.newestFirst
        CaptureTime.followsDeviceTimeZone = memoriesPreferences.value.days == .thisIPhone
        _memories = State(initialValue: memories)
        let mosaic = MemoriesModel(
            context: dependencies.modelContainer.mainContext, store: dependencies.momentSaver.store, thumbnails: dependencies.thumbnails,
            separatesWindow: true
        )
        mosaic.newestFirst = memoriesPreferences.value.newestFirst
        _mosaic = State(initialValue: mosaic)
        let vault = MemoriesModel(
            context: dependencies.modelContainer.mainContext, store: dependencies.momentSaver.store, thumbnails: dependencies.thumbnails,
            separatesWindow: true
        )
        vault.showsVault = true
        _vault = State(initialValue: vault)
        let flow = Self.onboardingFlow(context: dependencies.modelContainer.mainContext, permissions: dependencies.permissions, surprises: surprises, celebrations: dependencies.celebrations)
        let showsOnboarding = !dependencies.skipsOnboarding && !flow.isCompleted
        _onboarding = State(initialValue: showsOnboarding ? flow : nil)
        whatsNew = dependencies.whatsNewPreferences
        journalingFixture = dependencies.journalingFixture
        router.offersJournaling = JournalingAvailability.isOffered(fixture: dependencies.journalingFixture)
        // A new install (or an onboarding not finished before the update) meets the new pages instead.
        if showsOnboarding { whatsNew.markSeen() }
        _showsWhatsNew = State(initialValue: !showsOnboarding && whatsNew.value.isDue)
    }

    /// Everything a screen may read, for the app's window and the vault's.
    private var appEnvironment: AppEnvironment {
        AppEnvironment(apply: { [self] content in AnyView(applyEnvironment(content)) })
    }

    private func applyEnvironment(_ content: some View) -> some View {
        content
            .environment(\.statusBarOnTop, statusBarOnTop)
            .environment(router)
            .environment(\.permissions, permissions)
            .environment(\.camera, camera)
            .environment(\.momentSaver, momentSaver)
            .environment(memoriesPreferences)
            .environment(moviePreferences)
            .environment(movieExports)
            .environment(shrinks)
            .environment(privacyPreferences)
            .environment(appearancePreferences)
            .environment(appLock)
            .environment(appLock.pattern)
            .environment(appLock.session)
            // Without a pattern (a backup restored on a new iPhone) nothing could open them: open.
        .environment(\.locksOpen, appLock.session.isOpen || appLock.pattern?.isSet != true)
            .environment(\.appEraser, eraser)
            .environment(\.tipStore, tipStore)
            .environment(\.celebrations, celebrations)
            .environment(\.didEraseEverything, startOver)
            .environment(\.replayOnboarding, replayOnboarding)
            .environment(\.mediaLibrary, memories.library)
    }

    /// N27: what the vault's window shows.
    private var vaultContent: AnyView {
        guard let stage = vaultStage, let pattern = appLock.pattern else { return AnyView(EmptyView()) }
        let thisYear = Calendar.current.component(.year, from: Date())
        return AnyView(
            applyEnvironment(
                VaultRoot(
                    stage: stage, faceIDPassed: privacyPreferences.value.unlockWith == .faceIDThenPattern, pattern: pattern, model: vault,
                    thisYear: thisYear, opened: { vaultStage = .open }, close: { vaultStage = nil }
                )
            )
            .appLanguage()
        )
    }

    public var body: some View {
        Group {
            if let onboarding {
                OnboardingView(flow: onboarding) { tab in
                    router.selectedTab = tab
                    self.onboarding = nil
                    // A camera shortcut that came during onboarding (P8.1).
                    openHeldRoute()
                }
            } else {
                tabs
                    .accessibilityHidden(showsWhatsNew)
                    .environment(\.whatsNewShown, showsWhatsNew)
                    .overlay {
                        if showsWhatsNew { WhatsNewView(items: WhatsNewItem.unseen(since: whatsNew.value.seenRelease), onContinue: closeWhatsNew) }
                    }
            }
        }
        .onGeometryChange(for: Bool.self, of: { $0.safeAreaInsets.top > 0 }) { statusBarOnTop = $0 }
        .modifier(appEnvironment)
        // N27 PL10/PL11: the vault in its own window over everything, sheets too, under the lock screen.
        .background(VaultWindow(isShown: vaultStage != nil, content: vaultContent))
        // S05: the lock screen sits in its own window, over sheets too.
        .background(AppLockWindow(lock: appLock, isLocked: appLock.isLocked || appLock.isCovered))
        // The language chosen in Settings › Appearance, at once, for every screen and sheet.
        .appLanguage()
        // S04: light, dark and contrast for every window, sheets and the lock screen included.
        .background(WindowAppearance(settings: appearancePreferences.value))
        // Launch and every return to the app (notification permission may have changed in Settings).
        .onAppear {
            notificationTaps.listen(openSurprise)
            // P8.1: held until the launch is back and App Lock is open.
            openCameraShortcut()
            guard !appLock.isLocked else { return }
            resumeLaunch()
            openHeldRoute()
        }
        // Behind App Lock nothing opens: a recovered video in Review would play its sound under the lock screen.
        .onChange(of: appLock.isLocked) { _, locked in
            guard !locked else { return }
            resumeLaunch()
            openHeldRoute()
        }
        // mimodays://today (and the other tabs), …/settings, …/capture?prompt=<uuid>; a prompt is checked as a
        // notification's is. Not during onboarding.
        .onOpenURL { url in
            guard onboarding == nil, let route = AppRouter.route(from: url) else { return }
            // N14.4: the Lock Screen's Catch is a control: its camera may start by itself.
            CameraShortcut.isOpening = route == CameraShortcut.route && url.query()?.contains("control=1") == true
            defer { CameraShortcut.isOpening = false }
            open(route)
        }
        // Planned surprises carry their words: scheduled again in the language just chosen.
        .onChange(of: AppLanguage.shared.code) {
            SurpriseNotificationHandler.registerActions()
            Task { await surprises.languageChanged() }
            publishWidgets()
        }
        // N27 PL10: a shake anywhere opens the vault; shake-to-undo makes way for it.
        .onReceive(NotificationCenter.default.publisher(for: .mimoDaysShake)) { _ in openVault() }
        .onChange(of: shakeOpensVault, initial: true) { _, opens in UIApplication.shared.applicationSupportsShakeToEdit = !opens }
        // P8.2: App Lock and Show photos in widgets reach the widgets at once.
        .onChange(of: privacyPreferences.value.appLock) { publishWidgets() }
        .onChange(of: privacyPreferences.value.widgetPhotos) { publishWidgets() }
        .alert(Text("This memory is no longer available.", bundle: .module), isPresented: $memoryGone) {}
        // R4: no pattern on this device for what's locked or in the vault: nothing changed, said once per launch.
        .alert(
            Text("Your pattern isn't on this iPhone yet", bundle: .module, comment: "N27 R4: alert when this device has no pattern but locked moments or the vault (a new iPhone before iCloud Keychain brings it, or a backup restored)"),
            isPresented: Binding(get: { appLock.pattern?.showsNoPatternNotice == true }, set: { if !$0 { appLock.pattern?.showsNoPatternNotice = false } })
        ) {
            Button(role: .cancel) {} label: { Text("OK", bundle: .module) }
            Button { router.open(.settings) } label: { Text("Set pattern", bundle: .module) }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text(
                "Until iCloud Keychain brings it, your locked moments are open here and Face ID or your passcode stands in for the pattern. Nothing was changed. You can also set a new pattern in Settings › Privacy & App Lock.",
                bundle: .module, comment: "N27 R4: what happens while this device has no pattern"
            )
        }
        .alert(Text("This moment didn't save", bundle: .module), isPresented: Binding(get: { !unsavedFacts.isEmpty }, set: { if !$0 { unsavedFacts = [] } })) {
            Button(role: .cancel) {} label: { Text("Not now", bundle: .module) }
            Button {
                let facts = unsavedFacts
                Task { @MainActor in
                    // After the alert has gone, so a second one can come.
                    if saveFacts(facts) { savedKind = .today; showsSavedToast = true }
                }
            } label: { Text("Try again", bundle: .module) }
                .keyboardShortcut(.defaultAction)
        }
        // S09: Memories follows a change at once.
        .onChange(of: memoriesPreferences.value.opensIn) { _, mode in memories.mode = mode.memoriesMode }
        .onChange(of: memoriesPreferences.value.newestFirst) { _, newestFirst in
            memories.newestFirst = newestFirst
            mosaic.newestFirst = newestFirst
            memories.scrolledRow = nil
            memories.refresh()
            mosaic.refresh()
        }
        .onChange(of: memoriesPreferences.value.days) { _, days in
            CaptureTime.followsDeviceTimeZone = days == .thisIPhone
            relabelDays(days)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .background {
                appLock.didEnterBackground()
                // N27: the vault locks when MimoDays leaves.
                vaultStage = nil
                // rev-app 10: iOS may wake the app to plan surprises ahead while it isn't opened.
                SurpriseBackgroundRefresh.schedule()
                // What changed while open (new, deleted, hidden moments) reaches the widgets.
                publishWidgets()
            }
            guard phase == .active else { return }
            // R5, R11: the pattern may have come from iCloud Keychain, or gone, while MimoDays was away.
            appLock.pattern?.refresh()
            appLock.pattern?.noteIfUnguarded(in: memories.library.context)
            Task {
                await appLock.didBecomeActive()
                // Held for a lock that didn't come after all.
                if !appLock.isLocked { openHeldRoute() }
            }
            refreshSurprises()
            purgeRecentlyDeleted()
            // P3d: what was shared to MimoDays from other apps comes in.
            Task { await ShareIntake.bringIn(shareInbox, library: memories.library, saver: momentSaver, lookup: camera.places.lookup) }
            // A fresh install or update, or a day turned meanwhile: the widgets get their shelf now, while the app is
            // in front, where WidgetKit reloads them at once.
            publishWidgets()
            // The iPhone may be in another zone now, or a moment came in from another one.
            checkDays()
        }
        .onReceive(NotificationCenter.default.publisher(for: CameraShortcut.requested)) { _ in openCameraShortcut() }
        // P6.1: what was taken on the Lock Screen comes in as moments.
        .onAppear { LockedCaptureIntake.start(saver: momentSaver) }
        // A new, edited, deleted or hidden moment reaches the widgets at once, not only when the app leaves (a reload
        // asked for in the background waits for iOS); a burst of saves writes the shelf once.
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { _ in
            daysCheckedIn = nil
            WidgetPublisher.invalidate(WidgetShelf.shared)
            widgetRefresh?.cancel()
            widgetRefresh = Task {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                publishWidgets()
            }
        }
        .onChange(of: router.capture != nil) { _, isOpen in CameraShortcut.openCameras += isOpen ? 1 : -1 }
        .onDisappear { if router.capture != nil { CameraShortcut.openCameras -= 1 } }
        // Midnight, a clock change or a new time zone: hours follow the device.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            refreshSurprises()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            NSTimeZone.resetSystemTimeZone()
            refreshSurprises()
            checkDays()
        }
    }

    private static func onboardingFlow(
        context: ModelContext, permissions: any PermissionService, surprises: SurpriseCoordinator, celebrations: CelebrationLog?
    ) -> OnboardingFlow {
        let flow = OnboardingFlow(permissions: permissions, store: SwiftDataOnboardingStore(context: context), surprises: OnboardingSurprises(surprises))
        flow.firstMomentCelebrated = { celebrations?.had(.firstMoment) }
        return flow
    }

    /// S08: everything is gone, so MimoDays starts again from onboarding with nothing open.
    /// The route the app was opened with, and the review iOS closed the app in, back as it was. Once.
    private func resumeLaunch() {
        guard !resumedLaunch else { return }
        resumedLaunch = true
        if let draft = camera.drafts.load() {
            if let onboarding {
                onboarding.resumeCapture(promptID: draft.promptID)
            } else {
                router.open(draft.repeatOf.map(Route.captureAgain) ?? .capture(promptID: draft.promptID))
            }
        }
        // P8.11: a moment being written when iOS closed the app; after the review, if there is one.
        if onboarding == nil, camera.writing.load() != nil { router.open(.write) }
        // After the review: it waits for Review to close.
        if let launchRoute { router.open(launchRoute) }
    }

    private func startOver() {
        // Delete all data: the widgets' copies go with it.
        WidgetPublisher(context: memories.library.context, store: memories.library.store, shelf: WidgetShelf.shared).purge()
        // …and what was shared but not brought in yet.
        shareInbox?.removeAll()
        router.isSettingsPresented = false
        // Nothing waits for the camera to close: everything is gone.
        router.held = nil
        router.heldSurprise = nil
        router.capture = nil
        router.writing = nil
        router.newMovie = nil
        router.moviesPath = []
        router.todayPath = NavigationPath()
        router.selectedTab = .today
        memories.refresh()
        mosaic.refresh()
        Task { await today.refresh() }
        closeWhatsNew()
        onboarding = Self.onboardingFlow(context: memories.library.context, permissions: permissions, surprises: surprises, celebrations: celebrations)
    }

    /// Journaling Suggestions' facts as moments; true when any saved. One that didn't is offered again.
    private func saveFacts(_ facts: [JournalingPick.Fact]) -> Bool {
        let privacy = camera.places.privacy()
        let unsaved = facts.filter { (try? momentSaver.saveText($0.draft(now: .now, privacy: privacy))) == nil }
        unsavedFacts = unsaved
        return unsaved.count < facts.count
    }

    /// DD04 has gone: what its Continue chose opens now.
    private func journalingDismissed() {
        let next = journalingNext
        journalingNext = nil
        switch next {
        case let .add(media, facts):
            // P5.1 DD05: each fact a moment in words (a mood a mood moment) at once; the photos and videos through
            // the import review.
            let saved = saveFacts(facts)
            if !media.isEmpty {
                let model = PhotoImportModel(library: memories.library, saver: momentSaver, lookup: camera.places.lookup)
                model.start(media.map(JournalingMediaItem.init))
                journalingImport = model
            } else if saved {
                savedKind = .today
                showsSavedToast = true
            }
        case let .write(prompt):
            router.writing = WriteRequest(prompt: prompt)
        case .chooseAgain:
            router.isPickingJournaling = true
        case nil:
            break
        }
    }

    /// LL03's Continue, or the onboarding pages shown again: not shown again.
    private func closeWhatsNew() {
        whatsNew.markSeen()
        showsWhatsNew = false
    }

    /// Help › "Show the introduction again".
    private func replayOnboarding() {
        closeWhatsNew()
        router.isSettingsPresented = false
        let flow = Self.onboardingFlow(context: memories.library.context, permissions: permissions, surprises: surprises, celebrations: celebrations)
        flow.restart()
        onboarding = flow
    }

    /// S09's This iPhone: the days go by the zone the iPhone is in now.
    private func checkDays() {
        let zone = TimeZone.current
        guard memoriesPreferences.value.days == .thisIPhone, daysCheckedIn != zone.identifier else { return }
        daysCheckedIn = zone.identifier
        Task {
            guard await MomentDays.differ(memories.library.context.container, days: .thisIPhone, deviceZone: zone),
                  memoriesPreferences.value.days == .thisIPhone else { return }
            relabelDays(.thisIPhone)
        }
    }

    /// S09: every moment's day for the chosen time zone; Memories reads them again when any moved.
    private func relabelDays(_ days: MemoriesSettings.Days) {
        do {
            if try MomentDays.relabel(memories.library.context, days: days) > 0 { memories.refresh() }
        } catch {
            Logger(subsystem: "MimoDays", category: "Settings").error("Relabelling days failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Moments in Recently deleted longer than 30 days go for good.
    private func purgeRecentlyDeleted() {
        let library = memories.library
        do {
            try DeletionStore(context: library.context, store: library.store).purgeExpired()
        } catch {
            Logger(subsystem: "MimoDays", category: "Deletion").error("Purging Recently deleted failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// In time it's "A little surprise"; too late it's a plain capture, never backdated (doc 01). During onboarding
    /// its camera opens over the page, which comes back when it closes (P2.0).
    private func openSurprise(_ promptID: UUID) {
        // `open` holds it for the launch's draft and App Lock, then hands it to onboarding if that's up (rev-surprises 2).
        open(.capture(promptID: promptID))
    }

    /// P8.1: Siri, Shortcuts, the Action button or a control asked for the camera.
    private func openCameraShortcut() {
        guard CameraShortcut.take(inBackground: scenePhase == .background) else { return }
        CameraShortcut.isOpening = true
        defer { CameraShortcut.isOpening = false }
        open(CameraShortcut.route)
    }

    /// The camera or Write a moment closed: what came meanwhile opens now, unless App Lock came down meanwhile - then
    /// it waits for the unlock and goes through `open`, which checks a surprise is still in time (rev-codex-surprises 2).
    private func coverDismissed() {
        guard appLock.isLockedOrDue else { return router.captureDismissed() }
        guard router.capture == nil, router.writing == nil else { return }
        heldRouteMayStart = false
        if let surprise = router.heldSurprise {
            heldRoute = .capture(promptID: surprise)
        } else if let held = router.held {
            heldRoute = held
        }
        router.heldSurprise = nil
        router.held = nil
    }

    private func openHeldRoute() {
        // Not before the launch's review is back, which would then close what this opened.
        guard resumedLaunch, let heldRoute else { return }
        self.heldRoute = nil
        CameraShortcut.isOpening = heldRouteMayStart
        defer { CameraShortcut.isOpening = false }
        open(heldRoute)
    }

    /// Behind App Lock nothing opens (a recovered Review would play under the lock screen): it waits for the unlock,
    /// and a surprise is checked then. With the camera or Review up, a surprise waits for them to close and opens then
    /// if still in time (P2.0); a plain camera is dropped, and a link waits in the router.
    private func open(_ route: Route) {
        if router.capture != nil, case let .capture(promptID) = route {
            // Its own camera is up already: nothing more to open.
            if let promptID, router.capture?.promptID != promptID { router.heldSurprise = promptID }
            return
        }
        if router.capture != nil, case .captureAgain = route { return }
        // Words being written: a surprise waits for them and opens then only if still in time (rev-surprises 3).
        if router.writing != nil, case let .capture(promptID?) = route {
            router.heldSurprise = promptID
            return
        }
        // Before the launch's review is back (a tap iOS kept for the app as it opens), it waits for it.
        guard resumedLaunch, !appLock.isLockedOrDue else {
            // A surprise waiting there stays ahead of a plain camera (rev-codex-surprises 3).
            if case .capture(_?)? = heldRoute, route == CameraShortcut.route { return }
            heldRoute = route
            heldRouteMayStart = CameraShortcut.isOpening
            return
        }
        if let onboarding, case let .capture(promptID?) = route {
            onboarding.openSurprise(promptID)
            return
        }
        // A camera shortcut waits for onboarding to finish (P8.1); its own first capture is part of it.
        if onboarding != nil, route == CameraShortcut.route {
            heldRoute = route
            heldRouteMayStart = CameraShortcut.isOpening
            return
        }
        if case let .capture(promptID?) = route {
            router.open(.capture(promptID: surprises.open(promptID: promptID) ? promptID : nil))
        } else if case let .memory(id) = route, !isShowable(id) {
            // P8.2: checked once unlocked; the widget may be older than a delete or a hide.
            router.open(.tab(.memories))
            memoryGone = true
        } else {
            router.open(route)
        }
    }

    /// N27: there's a vault to open by shaking.
    private var shakeOpensVault: Bool {
        privacyPreferences.value.shakeOpensVault && appLock.pattern?.isSet == true
    }

    /// N27 PL10a/b: "Face ID, then pattern" asks Face ID over the blur first; otherwise the pad at once. R4: with no
    /// pattern on this device, a vault with moments in it opens with Face ID or the passcode.
    private func openVault() {
        let noPattern = appLock.pattern?.isSet != true && privacyPreferences.value.shakeOpensVault && vaultHasAnything
        guard shakeOpensVault || noPattern, onboarding == nil, vaultStage == nil, !appLock.isLocked, !appLock.isCovered else { return }
        // Its pad has no countdown of its own: a wait that's over ends here.
        appLock.pattern?.waitEnded()
        guard noPattern || appLock.unlockWith == .faceIDThenPattern else {
            vaultStage = .pattern
            return
        }
        vaultStage = .faceID
        Task {
            let reason = String(appLocalized: "Open the vault", bundle: .module, comment: "Why Face ID is asked for: to open the vault (N27)")
            // R2: no passcode passes this step; the pattern (when there is one) still follows.
            let confirmed = await appLock.confirm(reason, orNoPasscode: true)
            // Closed meanwhile (MimoDays went to the background): stays closed.
            guard vaultStage == .faceID else { return }
            // A pattern that came from iCloud Keychain during Face ID is drawn now (R5).
            appLock.pattern?.refresh()
            vaultStage = confirmed ? (appLock.pattern?.isSet != true ? .open : .pattern) : nil
        }
    }

    private var vaultHasAnything: Bool {
        let context = memories.library.context
        let moments = (try? context.fetchCount(FetchDescriptor<Moment>(predicate: #Predicate { $0.isInVault && $0.deletedAt == nil }))) ?? 0
        let collections = (try? context.fetchCount(FetchDescriptor<MomentCollection>(predicate: #Predicate { $0.isInVault }))) ?? 0
        return moments + collections > 0
    }

    private func isShowable(_ id: UUID) -> Bool {
        let context = memories.library.context
        guard let moment = try? context.fetch(FetchDescriptor<Moment>(predicate: #Predicate { $0.id == id && $0.deletedAt == nil && !$0.isInVault })).first
        else { return false }
        return !MemoryVisibility(context: context).isHidden(moment)
    }

    private func publishWidgets() {
        let publisher = WidgetPublisher(context: memories.library.context, store: memories.library.store, shelf: WidgetShelf.shared)
        let privacy = privacyPreferences.value
        Task { await publisher.publish(privacy: privacy, language: AppLanguage.shared.current) }
    }

    private func refreshSurprises() {
        Task { await surprises.refresh() }
    }

    /// DG.1: the latest moment for the camera's thumbnail; a tap closes the camera and opens it on Today.
    private var lastCapture: LastCapture? {
        guard let latest = today.latest else { return nil }
        // R12: a locked one shows no picture while the locks are closed.
        let hidden = latest.isLocked && !appLock.session.isOpen && appLock.pattern?.isSet == true
        let image = hidden ? nil : today.image(latest.thumbnailPath, TodayModel.tilePixels) ?? today.image(latest.picture, TodayModel.heroPixels)
        return LastCapture(image: image) { [router, today] in
            // A tap on the last capture wins over a link that waited for the camera to close.
            router.held = nil
            router.capture = nil
            router.selectedTab = .today
            var path = NavigationPath()
            path.append(MemoriesRoute.moment(today.pager(from: latest.id)))
            router.todayPath = path
        }
    }

    private var tabs: some View {
        @Bindable var router = router
        return TabView(selection: $router.selectedTab) {
            ForEach(MainTab.allCases, id: \.self) { tab in
                Tab(value: tab) {
                    if tab == .movies {
                        // Movies' screens are opened from outside the tab too (a new movie, its export's Done).
                        NavigationStack(path: $router.moviesPath) { MoviesScreen() }
                    } else if tab == .today {
                        // The camera's last capture opens on Today.
                        NavigationStack(path: $router.todayPath) { TodayView(model: today) }
                            .tileMotionScreen(.today)
                    } else {
                        NavigationStack {
                            switch tab {
                            case .memories: MemoriesView(model: memories, mosaic: mosaic)
                            case .map: MapScreen()
                            case .today, .movies: EmptyView()
                            }
                        }
                        // A Mosaic piece grows into its Memory Card (U40).
                        .environment(\.mosaicZoom, tab == .memories ? mosaicZoom : nil)
                        // H.9: the pages pushed on the tab move as it does.
                        .tileMotionScreen(tab == .map ? .map : .memories)
                    }
                } label: {
                    Label { Text(tab.title) } icon: { tab.icon.image }
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tint(ColorToken.textLink.color)
        .sheet(isPresented: $router.isSettingsPresented) {
            SettingsScreen(surprises: surprises)
        }
        .fullScreenCover(item: $router.capture, onDismiss: coverDismissed) { request in
            CaptureFlowView(request: request, lastCapture: lastCapture, promptExpiry: request.promptID.flatMap(surprises.expiry)) { saved in
                if let promptID = saved.promptID { surprises.captured(promptID: promptID, momentID: saved.momentID) }
                savedKind = saved.thenNow
                showsSavedToast = true
            }
        }
        .sheet(item: $router.writing, onDismiss: coverDismissed) { request in
            if request.recordsVoice {
                // As a mood: nothing is kept on disk but the voice note's temporary file, gone on Cancel.
                VoiceMomentView(model: WriteMomentModel(
                    kind: .voice, now: CaptureTime(instant: .now, timeZone: .current), drafts: nil, places: camera.places, voice: camera.voice
                )) { moment in
                    if moment.voiceNotes.first?.transcript == nil {
                        let id = moment.id, transcriber = camera.voice.transcriber, saver = momentSaver
                        Task { await SavedTranscripts.fill(id, context: saver.context, store: saver.store, transcriber: transcriber) }
                    }
                    savedKind = .today
                    showsSavedToast = true
                }
            } else if request.logsMood {
                // A mood is one tap: nothing is kept on disk, and the words being written elsewhere stay untouched.
                LogMoodView(model: WriteMomentModel(kind: .mood, now: CaptureTime(instant: .now, timeZone: .current), drafts: nil, places: camera.places)) { _ in
                    savedKind = .today
                    showsSavedToast = true
                }
            } else {
                WriteMomentView(model: WriteMomentModel(
                    draft: camera.writing.load(), now: CaptureTime(instant: .now, timeZone: .current), drafts: camera.writing, places: camera.places,
                    prompt: request.prompt
                )) { _ in
                    savedKind = .today
                    showsSavedToast = true
                }
            }
        }
        // P8.12, P5.1: Apple's picker, DD04, then the moments, the import review or Write a moment; closing returns to Today.
        .journalingPicker(isPresented: $router.isPickingJournaling, fixture: journalingFixture) { load in
            journaling = JournalingModel(load: load)
        }
        .sheet(item: $journaling, onDismiss: journalingDismissed) { model in
            JournalingSheet(model: model) { next in
                journalingNext = next
                journaling = nil
            }
        }
        .fullScreenCover(item: $journalingImport) { model in
            PhotoImportView(model: model) {
                model.discard()
                journalingImport = nil
            } imported: {
                model.discard()
                journalingImport = nil
            }
        }
        .overlay(alignment: .bottom) {
            if showsSavedToast {
                SavedToast(kind: savedKind)
                    .padding(.bottom, 100)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task {
                        AccessibilityNotification.Announcement(savedKind.announcement).post()
                        try? await Task.sleep(for: .seconds(2.5))
                        withAnimation { showsSavedToast = false }
                    }
            }
        }
        .animation(.snappy, value: showsSavedToast)
    }
}

/// Camera access first (C06 explainer → system prompt, or C13a when it's off), then the camera, then review (C07).
struct CaptureFlowView: View {
    let request: CaptureRequest
    var lastCapture: LastCapture?
    /// The surprise's end: a shot taken from then on isn't its answer.
    var promptExpiry: Date?
    /// After the save, before the flow closes.
    var onSaved: @MainActor (SavedCapture) -> Void = { _ in }
    @Environment(\.permissions) private var permissions
    @Environment(\.camera) private var services
    @Environment(\.momentSaver) private var saver
    @Environment(\.mediaLibrary) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var step: CameraAccessStep?
    @State private var camera: CameraModel?
    @State private var review: ReviewModel?
    @State private var restoredDraft = false
    /// From the camera explainer's Continue until iOS has answered.
    @State private var requestsCamera = false
    /// The flow was closed (a notification or a link took over): a late step doesn't ask iOS for anything.
    @State private var isGone = false

    var body: some View {
        Group {
            // A capture waiting in Review is saved or dropped whatever camera access is now (taken away in Settings
            // meanwhile, or after a relaunch).
            if let review {
                ReviewView(model: review) {
                    self.review = nil
                } onSave: {
                    try await save(review)
                }
            } else {
                cameraStep
            }
        }
        .task { await refresh() }
        // The screen stays upright; the camera turns its own controls with the phone (C.3).
        .onAppear { OrientationLock.set(.portrait) }
        .onDisappear {
            isGone = true
            OrientationLock.set(nil)
        }
        // Coming back from Settings with access turned on, or to a camera an error stopped.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task {
                    await refresh()
                    await camera?.recover()
                }
            }
        }
    }

    @ViewBuilder
    private var cameraStep: some View {
        switch step {
        case nil:
            CameraPalette.background.ignoresSafeArea()
        case .explain:
            PermissionExplainerView(screen: .camera) {
                // The explainer goes first, so the system prompt never shows over it.
                guard !requestsCamera else { return }
                requestsCamera = true
                withAnimation(.easeOut(duration: 0.2)) { step = nil } completion: {
                    // Closed or left while the explainer went: iOS would ask with nothing of ours on screen, or not at
                    // all in the background. The explainer comes back the next time the camera opens.
                    guard !isGone, scenePhase == .active else {
                        requestsCamera = false
                        if !isGone { step = .explain }
                        return
                    }
                    Task {
                        let status = await permissions.request(.camera)
                        requestsCamera = false
                        show(CameraAccessStep(status))
                    }
                }
            }
        case .openSettings:
            PermissionExplainerView(screen: .cameraOff) {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            } secondary: {
                dismiss()
            }
        case .camera:
            if let camera {
                CameraView(model: camera, lastCapture: lastCapture) { dismiss() }
            } else {
                CameraPalette.background.ignoresSafeArea()
            }
        }
    }

    /// Keeps the moment, then closes. A failure leaves review as it is, so Try again works.
    private func save(_ review: ReviewModel) async throws {
        guard let saver else { throw SaveError.failed }
        // Words not worked out yet come later, into the saved note: Save doesn't wait for them.
        review.cancelTranscription()
        let moment = try await saver.save(review.momentDraft)
        // N13: Keep the whole video was off. The moment is saved either way; a cut that fails keeps the ends.
        if review.cutsOnSave, let edits = review.edits, let library {
            do {
                try await MomentTrimmer(library: library).cut(moment, to: edits)
            } catch {
                Logger(subsystem: "MimoDays", category: "Trim").error("Cutting on save failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        if moment.voiceNotes.first?.transcript == nil, !moment.voiceNotes.isEmpty {
            let id = moment.id, transcriber = (services ?? .simulated).voice.transcriber
            Task { await SavedTranscripts.fill(id, context: saver.context, store: saver.store, transcriber: transcriber) }
        }
        review.stopPlayback()
        review.clearDraft()
        let thenNow: SavedToast.Kind = review.repeatOf == nil ? .today : moment.repeatOfMomentID == nil ? .originalGone : .thenNow
        onSaved(SavedCapture(
            momentID: moment.id, promptID: review.promptID, main: review.main, selfie: review.selfie, capturedAt: moment.capturedAt,
            thenNow: thenNow
        ))
        dismiss()
    }

    private func refresh() async {
        guard !requestsCamera else { return }
        let status = await permissions.status(of: .camera)
        // The system prompt may have come up meanwhile: its answer decides.
        guard !requestsCamera else { return }
        show(CameraAccessStep(status))
    }

    private func show(_ step: CameraAccessStep) {
        self.step = step
        // A review iOS closed mid-way comes back first, with or without camera access.
        if !restoredDraft {
            restoredDraft = true
            let services = services ?? .simulated
            if let draft = services.drafts.load() {
                review = ReviewModel(draft: draft, drafts: services.drafts, voice: services.voice, places: services.places)
            }
        }
        if step == .camera, camera == nil {
            let services = services ?? .simulated
            let permissions = permissions
            camera = CameraModel(
                engine: services.makeEngine(), store: services.settings, isSurprise: request.isSurprise,
                orientation: services.makeOrientation(),
                microphoneStatus: { await permissions.status(of: .microphone) },
                onCapture: { capture in
                    let drafts = services.drafts
                    let adopted = try? drafts.adopt(capture)
                    let inTime = promptExpiry.map { capture.capturedAt.instant < $0 } ?? true
                    review = ReviewModel(
                        capture: adopted ?? capture, promptID: inTime ? request.promptID : nil, repeatOf: request.repeatOf,
                        drafts: adopted == nil ? nil : drafts, voice: services.voice, places: services.places
                    )
                }
            )
            camera?.repeating = saver.flatMap { ThenNow.capturedTime(of: request.repeatOf, in: $0.context) }
            if request.mayStartByItself { camera?.startsByItself = camera?.settings.startsByItself ?? .off }
        }
    }
}

/// A moment that was just saved, for what comes after (C12 toast, O10, the surprise link).
struct SavedCapture {
    var momentID: UUID
    var promptID: UUID?
    var main: UIImage?
    var selfie: UIImage?
    var capturedAt: Date
    var thenNow = SavedToast.Kind.today
}

extension EnvironmentValues {
    /// What's New is over the tabs: Today doesn't ask for a rating behind it (N15).
    @Entry var whatsNewShown = false
}
