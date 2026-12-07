import Core
import DesignSystem
import SwiftUI

/// S05 with the app's preferences, App Lock and the library.
struct PrivacySettingsScreen: View {
    @Environment(PrivacyPreferences.self) private var preferences: PrivacyPreferences?
    @Environment(AppLock.self) private var lock: AppLock?
    @Environment(PatternLock.self) private var pattern: PatternLock?
    @Environment(\.mediaLibrary) private var library
    @State private var placeCount = 0
    @State private var setsPattern = false
    @State private var confirmsFaceIDForLocked = false

    var body: some View {
        if let preferences, let lock, let library {
            @Bindable var preferences = preferences
            PrivacySettingsView(
                settings: $preferences.value,
                biometry: lock.biometry,
                unlockWith: lock.unlockWith,
                patternGrid: pattern?.grid,
                setPattern: {
                    Task { if await lock.confirmsNewPattern(pattern, in: library.context) { setsPattern = true } }
                },
                turnOnFaceIDForLocked: { confirmsFaceIDForLocked = true },
                placeCount: placeCount,
                turnOnLock: {
                    await lock.confirm(String(appLocalized: "Turn on App Lock", bundle: .module, comment: "Why Face ID is asked for: to turn App Lock on"))
                },
                removePlaces: {
                    do {
                        try PlaceEraser.removeAll(library.context)
                    } catch {
                        library.context.rollback()
                    }
                    placeCount = PlaceEraser.count(library.context)
                }
            )
            .onAppear { placeCount = PlaceEraser.count(library.context) }
            // N27: letting Face ID open locked moments asks for the pattern first.
            .fullScreenCover(isPresented: $confirmsFaceIDForLocked) {
                if let pattern {
                    PatternGate(lock: pattern, title: Text("Draw your pattern", bundle: .module)) { opened in
                        if opened { preferences.value.lockedOpenWithFaceID = true }
                        confirmsFaceIDForLocked = false
                    }
                    .appLanguage()
                }
            }
            .fullScreenCover(isPresented: $setsPattern) {
                PatternSetupView { new in
                    if let new { pattern?.setFirst(new) }
                    setsPattern = false
                }
                .appLanguage()
            }
        }
    }
}

/// S05: App Lock, what a moment keeps of where you were, and the way to the privacy statement and Delete all data.
struct PrivacySettingsView: View {
    @Binding var settings: PrivacySettings
    let biometry: AppLock.Biometry
    var unlockWith = PrivacySettings.UnlockMethod.faceID
    /// The pattern's grid; nil when there's none.
    var patternGrid: Int?
    var setPattern: () -> Void = {}
    var turnOnFaceIDForLocked: () -> Void = {}
    let placeCount: Int
    let turnOnLock: () async -> Bool
    let removePlaces: () -> Void
    @State private var confirmsRemoval = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            BackTitleBar(back: Text("Settings", bundle: .module), title: Text("Privacy", bundle: .module)) { dismiss() }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    sectionLabel(Text("App Lock", bundle: .module))
                    DataCard {
                        DataToggleRow(title: Text("Lock MimoDays", bundle: .module, comment: "S05's App Lock switch"), isOn: lockBinding)
                            .accessibilityIdentifier("privacySettings.appLock")
                        DataSeparator()
                        NavigationLink(value: SettingsRoute.unlockWith) {
                            SettingsValueRow(title: Text("Unlock with", bundle: .module), value: unlockWith.title(biometry))
                        }
                        .accessibilityIdentifier("privacySettings.unlockWith")
                        DataSeparator()
                        Menu {
                            Picker(selection: $settings.lockAfter) {
                                ForEach(PrivacySettings.LockDelay.allCases, id: \.self) { $0.title.tag($0) }
                            } label: {
                                Text("Lock after", bundle: .module)
                            }
                        } label: {
                            SettingsValueRow(title: Text("Lock after", bundle: .module), value: settings.lockAfter.title)
                        }
                        .accessibilityIdentifier("privacySettings.lockAfter")
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    DataNote(text: Text(
                        "Recently deleted always asks for \(biometry.name) when App Lock is on.", bundle: .module,
                        comment: "S05's note under App Lock, e.g. '…asks for Face ID…'"
                    ))
                    .padding(.horizontal, 22)
                    .padding(.top, 12)
                    patternSection
                    vaultSection
                    // P8.2 (AA03, AA04): photos in widgets are opt-in; App Lock keeps them off.
                    sectionLabel(Text("Widgets", bundle: .module))
                        .padding(.top, 26)
                    DataCard {
                        DataToggleRow(title: Text("Show photos in widgets", bundle: .module), isOn: widgetPhotosBinding)
                            .disabled(settings.appLock)
                            .opacity(settings.appLock ? 0.5 : 1)
                            .accessibilityIdentifier("privacySettings.widgetPhotos")
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    DataNote(text: settings.appLock
                        ? Text("App Lock keeps widgets private: they show only MimoDays and Open MimoDays.", bundle: .module)
                        : Text("Photos can appear on your Home Screen. Off by default.", bundle: .module))
                        .padding(.horizontal, 22)
                        .padding(.top, 12)
                    sectionLabel(Text("Places", bundle: .module))
                        .padding(.top, 26)
                    DataCard {
                        DataToggleRow(title: Text("Save a place with moments", bundle: .module), isOn: $settings.savesPlace)
                            .accessibilityIdentifier("privacySettings.savesPlace")
                        DataSeparator()
                        Menu {
                            Picker(selection: $settings.precision) {
                                ForEach(PrivacySettings.PlacePrecision.allCases, id: \.self) { $0.title.tag($0) }
                            } label: {
                                Text("Precision", bundle: .module)
                            }
                        } label: {
                            SettingsValueRow(title: Text("Precision", bundle: .module), value: settings.precision.title)
                        }
                        .accessibilityIdentifier("privacySettings.precision")
                        DataSeparator()
                        Button { confirmsRemoval = true } label: {
                            Text("Remove all places…", bundle: .module)
                                .textStyle(.rowTitle)
                                .foregroundStyle(ColorToken.textLink.color)
                                .padding(.horizontal, 16)
                                .frame(maxWidth: .infinity, minHeight: Size.rowHeight, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .disabled(placeCount == 0)
                        .opacity(placeCount == 0 ? 0.5 : 1)
                        .accessibilityIdentifier("privacySettings.removePlaces")
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    DataCard {
                        NavigationLink(value: SettingsRoute.dataUse(back: .privacy)) {
                            DataIconRow(icon: .glyphInfo, title: Text("How MimoDays uses your data", bundle: .module))
                        }
                        .accessibilityIdentifier("privacySettings.dataUse")
                        DataSeparator(leading: 64)
                        NavigationLink(value: SettingsRoute.deleteAll) {
                            DataIconRow(
                                icon: .glyphTrash,
                                title: Text(String(appLocalized: "Privacy row: delete all data", defaultValue: "Delete all data…", bundle: .module, comment: "Privacy settings (S05): row that opens Delete all data")),
                                titleColor: .textLink
                            )
                        }
                        .accessibilityIdentifier("privacySettings.deleteAll")
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 20)
                    DataNote(text: Text("Everything stays on this iPhone. No account, no ads, no tracking, no analytics.", bundle: .module))
                        .padding(.horizontal, 22)
                        .padding(.top, 12)
                }
                .buttonStyle(.plain)
                .padding(.top, 10)
                .padding(.bottom, 24)
            }
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
        .confirmationDialog(
            Text("Remove the place from \(placeCount) moments?", bundle: .module, comment: "S05's confirmation before every moment's place goes"),
            isPresented: $confirmsRemoval, titleVisibility: .visible
        ) {
            Button(role: .destructive, action: removePlaces) { Text("Remove places", bundle: .module) }
        } message: {
            Text("The moments stay. Imported photos and videos keep any location saved in their files. This can't be undone.", bundle: .module)
        }
    }

    /// N27 PL01: the pattern, and whether locked moments open with Face ID too.
    @ViewBuilder private var patternSection: some View {
        sectionLabel(Text("Pattern", bundle: .module, comment: "N27 PL01: section title in Privacy"))
            .padding(.top, 26)
        DataCard {
            if let patternGrid {
                NavigationLink(value: SettingsRoute.pattern) {
                    SettingsValueRow(
                        title: Text("Pattern", bundle: .module, comment: "N27 PL01: the row opening the pattern's page"),
                        value: Text("\(patternGrid) × \(patternGrid)", bundle: .module, comment: "N27 PL02: a grid size, e.g. '3 × 3'")
                    )
                }
                .accessibilityIdentifier("privacySettings.pattern")
                DataSeparator()
                DataToggleRow(title: Text("Locked moments open with \(biometry.title)", bundle: .module, comment: "N27 PL01: switch, e.g. 'Locked moments open with Face ID'"), isOn: lockedFaceIDBinding)
                    .accessibilityIdentifier("privacySettings.lockedOpenWithFaceID")
            } else {
                Button(action: setPattern) {
                    SettingsValueRow(title: Text("Set pattern", bundle: .module, comment: "N27 PL01: the row setting a pattern when there's none"), value: Text("Off", bundle: .module))
                }
                .accessibilityIdentifier("privacySettings.setPattern")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        DataNote(text: Text(
            "Locked moments and the vault open with your pattern. It keeps them from a casual look; it isn't encryption. A forgotten pattern can't be reset.",
            bundle: .module, comment: "N27 PL01: under the pattern rows"
        ))
        .padding(.horizontal, 22)
        .padding(.top, 12)
    }

    /// N27 PL01: shaking opens the vault; there's a vault only with a pattern.
    @ViewBuilder private var vaultSection: some View {
        sectionLabel(Text("Vault", bundle: .module, comment: "N27 PL01: section title in Privacy"))
            .padding(.top, 26)
        DataCard {
            // R4: open with no pattern too, or a vault from another device couldn't be reached with shaking off.
            DataToggleRow(title: Text("Shake to open the vault", bundle: .module, comment: "N27 PL01: switch"), isOn: $settings.shakeOpensVault)
                .accessibilityIdentifier("privacySettings.shakeOpensVault")
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        DataNote(text: Text(
            "Shake your iPhone anywhere in MimoDays, then draw your pattern. The vault shows nowhere else: not in Today, Memories, search, widgets, movies or counts.",
            bundle: .module, comment: "N27 PL01: under Shake to open the vault"
        ))
        .padding(.horizontal, 22)
        .padding(.top, 12)
    }

    /// Turning App Lock on asks for Face ID first, so nobody locks themselves out.
    private var lockBinding: Binding<Bool> {
        Binding {
            settings.appLock
        } set: { isOn in
            guard isOn else {
                settings.appLock = false
                return
            }
            Task {
                guard await turnOnLock() else { return }
                settings.appLock = true
                settings.widgetPhotos = false
            }
        }
    }

    private var lockedFaceIDBinding: Binding<Bool> {
        Binding { settings.lockedOpenWithFaceID } set: { isOn in
            if isOn { turnOnFaceIDForLocked() } else { settings.lockedOpenWithFaceID = false }
        }
    }

    private var widgetPhotosBinding: Binding<Bool> {
        Binding { settings.widgetPhotos && !settings.appLock } set: { settings.widgetPhotos = $0 }
    }

    private func sectionLabel(_ text: Text) -> some View {
        text.textStyle(.labelCaps)
            .foregroundStyle(ColorToken.textSecondary.color)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 22)
    }
}

extension PrivacySettings.LockDelay {
    var title: Text {
        switch self {
        case .immediately: Text("Leaving the app", bundle: .module)
        case .oneMinute: Text("After 1 minute", bundle: .module)
        case .fifteenMinutes: Text("After 15 minutes", bundle: .module)
        case .oneHour: Text("After 1 hour", bundle: .module)
        }
    }
}

extension PrivacySettings.PlacePrecision {
    var title: Text {
        switch self {
        case .city: Text("City", bundle: .module)
        case .exact: Text("Exact", bundle: .module)
        }
    }
}

/// S05 "How MimoDays uses your data": the privacy statement, in plain words.
struct DataUseView: View {
    /// The page it was opened from: Privacy, or Help's Privacy statement.
    var back = Text("Privacy", bundle: .module)
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    /// The site's privacy policy in the app's language (English lives at the top level).
    static func policyURL(_ locale: Locale) -> URL {
        let id = locale.identifier.replacingOccurrences(of: "_", with: "-")
        let code = AppLanguage.supported.first { $0.caseInsensitiveCompare(id) == .orderedSame }
            ?? AppLanguage.supported.first { $0 == locale.language.languageCode?.identifier }
            ?? "en"
        let path = code == "en" ? "" : code.lowercased() + "/"
        return URL(string: "https://mimodays.mrmaier.com/\(path)privacy-policy/")!
    }

    var body: some View {
        VStack(spacing: 0) {
            BackTitleBar(back: back) { dismiss() }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("How MimoDays uses your data", bundle: .module)
                        .textStyle(.displaySheet)
                        .foregroundStyle(ColorToken.textPrimary.color)
                        .accessibilityAddTraits(.isHeader)
                        .fixedSize(horizontal: false, vertical: true)
                    section(
                        Text("On this iPhone", bundle: .module),
                        Text("Your photos, videos, voice notes, notes, places, collections and movies are kept in MimoDays on this iPhone. There is no account and no MimoDays server.", bundle: .module)
                    )
                    section(
                        Text("Camera and microphone", bundle: .module),
                        Text("MimoDays uses them only while the camera is open or you record a voice note. A surprise never opens the camera by itself.", bundle: .module)
                    )
                    section(
                        Text("Places", bundle: .module),
                        Text("MimoDays checks where this iPhone is only while you're reviewing a capture or using the map, never in the background. To name the city, it asks Apple's map service. You can turn places off or remove them all.", bundle: .module)
                    )
                    section(
                        Text("Exports and backups", bundle: .module),
                        Text("Files leave MimoDays only when you share, export or back up. Exports leave out the exact place and voice notes unless you include them.", bundle: .module)
                    )
                    section(
                        Text("What MimoDays never does", bundle: .module),
                        Text("No ads, no tracking, no analytics, and nothing is sold or shared.", bundle: .module)
                    )
                    // The full policy on the website, for what this summary leaves out.
                    Link(destination: Self.policyURL(locale)) {
                        HStack(spacing: 6) {
                            Text("Privacy Policy", bundle: .module, comment: "How MimoDays uses your data (S05): link to the full privacy policy on the website")
                            Image(systemName: "arrow.up.right").imageScale(.small).accessibilityHidden(true)
                        }
                        .textStyle(.body)
                        .foregroundStyle(ColorToken.textLink.color)
                        .frame(minHeight: 44)
                    }
                    .padding(.top, 22)
                    .accessibilityIdentifier("dataUse.policy")
                }
                .padding(.horizontal, 22)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
    }

    private func section(_ title: Text, _ body: Text) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            title.textStyle(.displaySection)
                .foregroundStyle(ColorToken.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            body.textStyle(.body)
                .foregroundStyle(ColorToken.textBody.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 22)
    }
}
