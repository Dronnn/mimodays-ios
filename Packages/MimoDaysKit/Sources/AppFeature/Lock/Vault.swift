import Core
import DesignSystem
import Persistence
import SwiftData
import SwiftUI
import UIKit

/// N27: moments in the vault show nowhere but the vault: not in Today, Memories, the calendar, search, the Map,
/// widgets, On this day, movies or any count. They move in from a card, a day or a selection, and out again to
/// their own day. Backups keep them.
@MainActor
enum MomentVault {
    /// Moves moments into the vault or out of it; saved at once, taken back if it can't be.
    static func move(_ ids: [UUID], intoVault: Bool, in context: ModelContext) throws {
        let moments = try context.fetch(FetchDescriptor<Moment>(predicate: #Predicate { ids.contains($0.id) }))
        for moment in moments { moment.isInVault = intoVault }
        if intoVault { forgetRenders(with: moments) }
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    /// N31: a whole collection moves in with every moment in it, or out with them; a moment that's also in another
    /// collection in the vault stays there. Recently deleted's stay there, seen and recoverable (R13): put back, one
    /// goes into the vault with its collection. Saved at once.
    static func move(_ collection: MomentCollection, intoVault: Bool, in context: ModelContext) throws {
        collection.isInVault = intoVault
        // Out: every member, a Recently deleted one that got the flag some other way too.
        let moments = collection.memberships.compactMap(\.moment).filter { !intoVault || $0.deletedAt == nil }
        for moment in moments {
            let keptByAnother = moment.memberships.contains { $0.collection !== collection && $0.collection?.isInVault == true }
            // A Recently deleted one stays there, seen; put back, it goes into the vault (R13).
            moment.isInVault = moment.deletedAt == nil && (intoVault || keptByAnother)
        }
        if intoVault { forgetRenders(with: moments) }
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    /// R12: a movie made with a moment now in the vault is a draft again; its file, no longer kept, goes with the
    /// next clean-up of unused files.
    static func forgetRenders(with moments: [Moment]) {
        for project in Set(moments.flatMap { $0.movieClips.compactMap(\.project) }) where project.render != nil {
            project.render = nil
            project.status = .draft
        }
    }

    /// PL13 Delete: gone for good at once; Recently deleted would show them outside the vault.
    static func deleteForever(_ ids: Set<UUID>, in context: ModelContext, store: MediaStore) throws {
        let deletion = DeletionStore(context: context, store: store)
        try deletion.moveToRecentlyDeleted(ids)
        try deletion.deleteForever(ids)
    }

    /// PL09 "Move the day to the vault": the day's moments as they are now.
    static func moveDay(_ day: Int, in context: ModelContext) throws {
        let ids = try context.fetch(FetchDescriptor<Moment>(predicate: #Predicate { $0.localDay == day && $0.deletedAt == nil })).map(\.id)
        try move(ids, intoVault: true, in: context)
    }
}

extension Notification.Name {
    /// The iPhone was shaken, anywhere in MimoDays.
    static let mimoDaysShake = Notification.Name("MimoDaysShake")
}

extension UIWindow {
    /// N27 PL10: a shake opens the vault. The window sees every shake no view took.
    override open func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake { NotificationCenter.default.post(name: .mimoDaysShake, object: nil) }
        super.motionEnded(motion, with: event)
    }
}

/// §H0c "Glyph / Vault": a small safe with its dial.
struct VaultGlyph: View {
    var size: CGFloat = 22

    /// For menus, which show only images: drawn once, tinted like the other glyphs.
    @MainActor static let image: Image = {
        let renderer = ImageRenderer(content: VaultGlyph(size: 24).foregroundStyle(.black))
        renderer.scale = 3
        return renderer.uiImage.map { Image(uiImage: $0.withRenderingMode(.alwaysTemplate)) } ?? Image(systemName: "lock")
    }()

    var body: some View {
        Canvas { context, canvas in
            let unit = canvas.width / 24
            let line = StrokeStyle(lineWidth: 1.8 * unit, lineCap: .round, lineJoin: .round)
            context.stroke(Path(roundedRect: CGRect(x: 3 * unit, y: 4 * unit, width: 18 * unit, height: 15 * unit), cornerRadius: 3 * unit), with: .foreground, style: line)
            context.stroke(Path(ellipseIn: CGRect(x: 8.5 * unit, y: 8 * unit, width: 7 * unit, height: 7 * unit)), with: .foreground, style: line)
            var handle = Path()
            handle.move(to: CGPoint(x: 12 * unit, y: 11.5 * unit))
            handle.addLine(to: CGPoint(x: 14 * unit, y: 10 * unit))
            handle.move(to: CGPoint(x: 6 * unit, y: 19 * unit))
            handle.addLine(to: CGPoint(x: 6 * unit, y: 21 * unit))
            handle.move(to: CGPoint(x: 18 * unit, y: 19 * unit))
            handle.addLine(to: CGPoint(x: 18 * unit, y: 21 * unit))
            context.stroke(handle, with: .foreground, style: line)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// What the vault's window shows.
enum VaultStage: Equatable {
    /// Face ID is up over the blurred app ("Face ID, then pattern").
    case faceID
    /// PL10b: the pad over the blurred app.
    case pattern
    /// PL11-PL13.
    case open
}

/// N27 PL10a/b: the app blurred, the pad grown out of the middle; never a screen of its own (Andrew, 2026-12-05).
/// A tap outside or a wrong pattern closes it with no word. Then PL11: the vault.
struct VaultRoot: View {
    let stage: VaultStage
    /// Face ID came first ("Face ID, then pattern").
    var faceIDPassed = false
    let pattern: PatternLock
    let model: MemoriesModel
    let thisYear: Int
    let opened: () -> Void
    let close: () -> Void

    @State private var grown: Bool

    /// `grown`: the pad already full size, for snapshots.
    init(
        stage: VaultStage, faceIDPassed: Bool = false, pattern: PatternLock, model: MemoriesModel, thisYear: Int, grown: Bool = false,
        opened: @escaping () -> Void, close: @escaping () -> Void
    ) {
        self.stage = stage
        self.faceIDPassed = faceIDPassed
        self.pattern = pattern
        self.model = model
        self.thisYear = thisYear
        self.opened = opened
        self.close = close
        _grown = State(initialValue: grown)
    }

    var body: some View {
        ZStack {
            if stage == .open {
                VaultScreen(model: model, thisYear: thisYear, close: close)
                    .transition(.opacity)
            } else {
                Rectangle()
                    .fill(.regularMaterial)
                    .overlay(ColorToken.canvas.color.opacity(0.3))
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: close)
                    .accessibilityLabel(Text("Close", bundle: .module))
                    .accessibilityAddTraits(.isButton)
                if stage == .pattern {
                    PatternPad(grid: pattern.grid ?? 3, isEnabled: pattern.waitUntil == nil) { dots in
                        switch pattern.check(dots) {
                        case .right:
                            opened()
                            return .accepted
                        case .gone:
                            // R11: no pattern here any more. "Face ID, then pattern" had Face ID already.
                            if faceIDPassed {
                                opened()
                                return .accepted
                            }
                            Task {
                                if await AppLock.deviceOwner(String(appLocalized: "Open the vault", bundle: .module, comment: "Why Face ID is asked for: to open the vault (N27)"), orNoPasscode: true) {
                                    opened()
                                } else {
                                    close()
                                }
                            }
                            return .accepted
                        case .wrong, .waiting:
                            break
                        }
                        // Quietly: no message, no shake to show there's anything here.
                        close()
                        return .accepted
                    }
                    .frame(maxWidth: 300)
                    .padding(.horizontal, 44)
                    .scaleEffect(grown ? 1 : 0.2)
                    .opacity(grown ? 1 : 0)
                    .onAppear { withAnimation(.spring(duration: 0.35, bounce: 0.25)) { grown = true } }
                    .accessibilityIdentifier("vault.pad")
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: stage)
    }
}

/// N27 PL11-PL13: the vault's own Mosaic. Locks again when MimoDays goes to the background or after a minute
/// untouched.
struct VaultScreen: View {
    let model: MemoriesModel
    let thisYear: Int
    let close: () -> Void

    @State private var selection: Set<UUID>?
    @State private var confirmsDelete = false
    /// N31: collections moved here whole, each to move out whole.
    @State private var collections: [MomentCollection] = []
    @State private var keyboardIsUp = false
    @Environment(\.mediaLibrary) private var library

    static let idleLimit: TimeInterval = 60

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                topBar
                GeometryReader { proxy in
                    ScrollView {
                        if model.allIDs.isEmpty && collections.isEmpty {
                            empty
                        } else {
                            VStack(alignment: .leading, spacing: 0) {
                                header
                                if selection == nil { vaultCollections }
                                LazyVStack(spacing: 0) {
                                    MosaicMonths(model: model, width: proxy.size.width, selection: $selection)
                                }
                                Text("Locks again when the app goes to the background or after a minute untouched.", bundle: .module, comment: "N27 PL11: under the vault's moments")
                                    .textStyle(.noteMeta)
                                    .foregroundStyle(ColorToken.textSecondary.color)
                                    .padding(.horizontal, 26)
                                    .padding(.vertical, 24)
                            }
                        }
                    }
                }
                if let selection {
                    selectBar(selection)
                }
            }
            .background(ColorToken.canvas.color.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .memoriesDestinations(thisYear: thisYear)
        }
        // Moved out or edited from a card opened here.
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { _ in
            model.refresh()
            fetchCollections()
        }
        // Typing on the keyboard (its own window) and recording a voice note count as touches: closing would lose them.
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardIsUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardIsUp = false
            VaultWindow.lastTouch = Date()
        }
        .task {
            model.refresh()
            fetchCollections()
            VaultWindow.lastTouch = Date()
            // Untouched for a minute: closed.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                let touched = max(VaultWindow.lastTouch, AVVoiceRecorder.lastActive)
                if !keyboardIsUp, Date().timeIntervalSince(touched) >= Self.idleLimit { close() }
            }
        }
        .confirmationDialog(
            Text("Delete these \(selection?.count ?? 0) moments?", bundle: .module),
            isPresented: $confirmsDelete, titleVisibility: .visible
        ) {
            Button(role: .destructive) { delete() } label: { Text("Delete", bundle: .module) }
        } message: {
            Text("They're gone for good: the vault keeps nothing in Recently deleted.", bundle: .module, comment: "N27 PL13: under the question before deleting from the vault")
        }
        .accessibilityIdentifier("vault")
    }

    private var topBar: some View {
        TitleBar {
            if selection == nil {
                Button(action: close) {
                    HStack(spacing: 6) {
                        Icon.glyphLock.image.resizable().frame(width: 18, height: 18)
                        Text("Lock", bundle: .module, comment: "N27 PL11: closes the vault")
                            .textStyle(.reviewChip)
                    }
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .background(ChipBlob().fill(ColorToken.surfaceCard.color))
                    .frame(minHeight: Size.minimumTapTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 16)
                .accessibilityIdentifier("vault.lock")
            } else {
                barButton(Text("Cancel", bundle: .module)) { selection = nil }
                    .accessibilityIdentifier("vault.cancel")
            }
        } title: {
            if let selection {
                Text("\(selection.count) selected", bundle: .module)
                    .textStyle(.editorTitle)
                    .foregroundStyle(ColorToken.textPrimary.color)
            }
        } trailing: {
            if !model.allIDs.isEmpty {
                if let selection {
                    barButton(Text("Select all", bundle: .module)) {
                        self.selection = selection.count == model.allIDs.count ? [] : Set(model.allIDs)
                    }
                    .accessibilityIdentifier("vault.selectAll")
                } else {
                    barButton(Text("Select", bundle: .module)) { selection = [] }
                        .accessibilityIdentifier("vault.select")
                }
            }
        }
        .frame(height: 52)
    }

    private func barButton(_ title: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            title.textStyle(.editorCancel)
                .foregroundStyle(ColorToken.textLink.color)
                .padding(.horizontal, 20)
                .frame(minHeight: Size.minimumTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text("Vault", bundle: .module)
                    .textStyle(.screenTitle)
                    .accessibilityAddTraits(.isHeader)
                VaultGlyph(size: 28)
            }
            .foregroundStyle(ColorToken.textPrimary.color)
            (Text("\(model.allIDs.count) moments", bundle: .module) + Text(verbatim: " · ") + Text("only here", bundle: .module, comment: "N27 PL11: after the count under the vault's title"))
                .textStyle(.noteMeta)
                .foregroundStyle(ColorToken.textSecondary.color)
        }
        .padding(.horizontal, 26)
        .padding(.top, 8)
    }

    /// N31: each collection in the vault, with Move out of the vault, which brings it and its moments back.
    private var vaultCollections: some View {
        VStack(spacing: 8) {
            ForEach(collections) { collection in
                HStack(spacing: 10) {
                    Icon.glyphCollection.image.resizable().frame(width: 22, height: 22).accessibilityHidden(true)
                    Text(collection.title)
                        .textStyle(.rowTitle)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Button {
                        guard let library else { return }
                        try? MomentVault.move(collection, intoVault: false, in: library.context)
                        model.refresh()
                        fetchCollections()
                    } label: {
                        Text("Move out of the vault", bundle: .module)
                            .textStyle(TextStyle(.body, size: 14, weight: 700, relativeTo: .footnote))
                            .foregroundStyle(ColorToken.textLink.color)
                            .frame(minHeight: Size.minimumTapTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("vault.collection.moveOut")
                }
                .foregroundStyle(ColorToken.textPrimary.color)
                .padding(.horizontal, 16)
                .background(ColorToken.surfaceCard.color, in: HandCutCard())
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, collections.isEmpty ? 0 : 14)
    }

    private func fetchCollections() {
        guard let library else { return }
        collections = (try? library.context.fetch(FetchDescriptor<MomentCollection>(
            predicate: #Predicate { $0.isInVault }, sortBy: [SortDescriptor(\.sortOrder)]
        ))) ?? []
    }

    /// PL12.
    private var empty: some View {
        VStack(spacing: 14) {
            VaultGlyph(size: 44)
                .foregroundStyle(ColorToken.textSecondary.color)
                .padding(.top, 120)
            Text("Nothing in here yet", bundle: .module, comment: "N27 PL12: the empty vault's title")
                .textStyle(.displaySheet)
                .foregroundStyle(ColorToken.textPrimary.color)
            Text(
                "Open a moment, tap ••• and choose Move to the vault. It leaves Today, Memories, the calendar, search, widgets, movies and the counts.",
                bundle: .module, comment: "N27 PL12: the empty vault's text"
            )
            .textStyle(.sheetBody)
            .foregroundStyle(ColorToken.textSecondary.color)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 36)
        }
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("vault.empty")
    }

    /// PL13: Move out, Delete.
    private func selectBar(_ selection: Set<UUID>) -> some View {
        HStack {
            Button { moveOut(selection) } label: {
                VStack(spacing: 4) {
                    VaultGlyph(size: 24)
                    Text("Move out", bundle: .module, comment: "N27 PL13: back to Memories, on its own day").textStyle(.reviewChip)
                }
                .frame(maxWidth: .infinity, minHeight: Size.minimumTapTarget)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("vault.moveOut")
            Button { confirmsDelete = true } label: {
                VStack(spacing: 4) {
                    Icon.glyphTrash.image.resizable().frame(width: 24, height: 24)
                    Text("Delete", bundle: .module).textStyle(.reviewChip)
                }
                .frame(maxWidth: .infinity, minHeight: Size.minimumTapTarget)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("vault.delete")
        }
        .buttonStyle(.plain)
        .foregroundStyle(ColorToken.textPrimary.color)
        .disabled(selection.isEmpty)
        .opacity(selection.isEmpty ? 0.5 : 1)
        .padding(.vertical, 8)
        .background(ColorToken.surfaceCard.color.ignoresSafeArea(edges: .bottom))
    }

    private func moveOut(_ ids: Set<UUID>) {
        guard let library else { return }
        try? MomentVault.move(Array(ids), intoVault: false, in: library.context)
        selection = nil
        model.refresh()
    }

    private func delete() {
        guard let library, let ids = selection else { return }
        try? MomentVault.deleteForever(ids, in: library.context, store: library.store)
        selection = nil
        model.refresh()
    }
}

/// Applies a set of environment values given as a function, so two windows can share them.
struct AppEnvironment: ViewModifier {
    let apply: (AnyView) -> AnyView

    func body(content: Content) -> some View {
        apply(AnyView(content))
    }
}

/// N27: the vault in a window of its own over the app (sheets included) and under the lock screen, so the blur
/// covers whatever is open.
struct VaultWindow: UIViewRepresentable {
    let isShown: Bool
    let content: AnyView

    func makeUIView(context: Context) -> Anchor { Anchor() }

    func updateUIView(_ view: Anchor, context: Context) {
        view.update(isShown: isShown, content: content)
    }

    /// The vault's window, noting every touch (sheets and the editor opened from the vault too).
    final class TouchedWindow: UIWindow {
        override func sendEvent(_ event: UIEvent) {
            if event.type == .touches { VaultWindow.lastTouch = Date() }
            super.sendEvent(event)
        }
    }

    /// For the vault's minute untouched.
    @MainActor static var lastTouch = Date()

    final class Anchor: UIView {
        private var vaultWindow: UIWindow?
        private var host: UIHostingController<AnyView>?

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        func update(isShown: Bool, content: AnyView) {
            if isShown {
                guard let scene = window?.windowScene else { return }
                if vaultWindow == nil {
                    let window = TouchedWindow(windowScene: scene)
                    window.windowLevel = .alert
                    let host = UIHostingController(rootView: content)
                    host.view.backgroundColor = .clear
                    window.rootViewController = host
                    window.backgroundColor = .clear
                    vaultWindow = window
                    self.host = host
                }
                host?.rootView = content
                if let main = window { vaultWindow?.overrideUserInterfaceStyle = main.overrideUserInterfaceStyle }
                if vaultWindow?.isKeyWindow != true { vaultWindow?.makeKeyAndVisible() }
            } else if let vaultWindow {
                vaultWindow.isHidden = true
                self.vaultWindow = nil
                host = nil
                window?.makeKey()
            }
        }
    }
}
