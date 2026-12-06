import DesignSystem
import Persistence
import SwiftData
import SwiftUI

extension AppLock.Biometry {
    /// For a row on its own: "Face ID", or "Passcode".
    var title: String {
        self == .passcode
            ? String(appLocalized: "Passcode", bundle: .module, comment: "N27 PL01b: the iPhone's passcode as a way to unlock, on an iPhone without Face ID")
            : name
    }
}

extension PrivacySettings.UnlockMethod {
    func title(_ biometry: AppLock.Biometry) -> Text {
        switch self {
        case .faceID: Text(verbatim: biometry.title)
        case .pattern: Text("Pattern", bundle: .module, comment: "N27 PL01b: unlock with the pattern only")
        case .faceIDThenPattern: Text("\(biometry.title), then pattern", bundle: .module, comment: "N27 PL01b: both, e.g. 'Face ID, then pattern'")
        }
    }
}

/// N27 PL01b Privacy › Unlock with. A way with the pattern, picked before there is one, sets the pattern first.
struct UnlockWithScreen: View {
    @Environment(PrivacyPreferences.self) private var preferences: PrivacyPreferences?
    @Environment(AppLock.self) private var lock: AppLock?
    @Environment(PatternLock.self) private var pattern: PatternLock?
    @Environment(\.mediaLibrary) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var settingUp: PrivacySettings.UnlockMethod?

    var body: some View {
        let biometry = lock?.biometry ?? .faceID
        VStack(spacing: 0) {
            BackTitleBar(back: Text("Privacy", bundle: .module), title: Text("Unlock with", bundle: .module, comment: "N27 PL01b: title of the page choosing how App Lock opens")) { dismiss() }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    DataCard {
                        ForEach(PrivacySettings.UnlockMethod.allCases, id: \.self) { method in
                            if method != .faceID { DataSeparator() }
                            CheckRow(title: method.title(biometry), isSelected: lock?.unlockWith == method) { choose(method) }
                                .accessibilityIdentifier("unlockWith.\(method.rawValue)")
                        }
                    }
                    .padding(.horizontal, 16)
                    DataNote(text: Text(
                        "\(biometry.title), then pattern: both every time, \(biometry.title) first, then your pattern. Double protection. \(biometry.title) or Pattern alone: just that one.",
                        bundle: .module, comment: "N27 PL01b: under the choices, e.g. 'Face ID, then pattern: both every time, Face ID first, then your pattern…'"
                    ))
                    .padding(.horizontal, 22)
                    .padding(.top, 12)
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
        .fullScreenCover(item: $settingUp) { method in
            PatternSetupView { new in
                // One that came from iCloud Keychain meanwhile stays, and is asked for from now on.
                if let new, pattern?.setFirst(new) == true || pattern?.isSet == true {
                    preferences?.value.unlockWith = method
                }
                settingUp = nil
            }
            .appLanguage()
        }
    }

    private func choose(_ method: PrivacySettings.UnlockMethod) {
        if method.usesPattern, pattern?.isSet != true {
            Task {
                guard let lock, let library, await lock.confirmsNewPattern(pattern, in: library.context) else { return }
                settingUp = method
            }
        } else {
            preferences?.value.unlockWith = method
        }
    }
}

extension PrivacySettings.UnlockMethod: Identifiable {
    var id: Self { self }
}

/// N27 PL01c Privacy › Pattern: change it or turn it off, each after drawing the one there is.
struct PatternSettingsScreen: View {
    @Environment(PrivacyPreferences.self) private var preferences: PrivacyPreferences?
    @Environment(PatternLock.self) private var pattern: PatternLock?
    @Environment(\.mediaLibrary) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var step: Step?

    enum Step: Identifiable {
        case checkToChange
        case change
        case checkToTurnOff

        var id: Self { self }
    }

    var body: some View {
        VStack(spacing: 0) {
            BackTitleBar(back: Text("Privacy", bundle: .module), title: Text("Pattern", bundle: .module, comment: "N27 PL01c: title of the pattern's page")) { dismiss() }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    DataCard {
                        Button { step = .checkToChange } label: {
                            SettingsValueRow(title: Text("Change pattern", bundle: .module, comment: "N27 PL01c"), value: Text(verbatim: ""))
                        }
                        .accessibilityIdentifier("pattern.change")
                        DataSeparator()
                        Button { step = .checkToTurnOff } label: {
                            Text("Turn pattern off", bundle: .module, comment: "N27 PL01c")
                                .textStyle(.rowTitle)
                                .foregroundStyle(ColorToken.textLink.color)
                                .padding(.horizontal, 16)
                                .frame(maxWidth: .infinity, minHeight: Size.rowHeight, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("pattern.turnOff")
                    }
                    .padding(.horizontal, 16)
                    DataNote(text: Text(
                        "Both ask for your pattern first. Turning it off opens your locked moments and brings the vault's moments back to Memories.",
                        bundle: .module, comment: "N27 PL01c: under Change pattern and Turn pattern off"
                    ))
                    .padding(.horizontal, 22)
                    .padding(.top, 12)
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
        .fullScreenCover(item: $step) { step in
            Group {
                switch step {
                case .change:
                    PatternSetupView { new in
                        if let new { pattern?.set(new) }
                        self.step = nil
                    }
                case .checkToChange, .checkToTurnOff:
                    if let pattern {
                        PatternGate(lock: pattern, title: Text("Draw your current pattern", bundle: .module, comment: "N27 PL01c: drawing the old pattern before changing or turning it off")) { opened in
                            guard opened else { self.step = nil; return }
                            if step == .checkToChange {
                                self.step = .change
                            } else {
                                turnOff()
                                self.step = nil
                            }
                        }
                    }
                }
            }
            .appLanguage()
        }
    }

    /// The locks go first: if they can't, the pattern stays, so nothing is left locked with no way in.
    private func turnOff() {
        // R1: no pattern on this device (it went meanwhile): nothing to turn off, every flag stays.
        guard pattern?.isSet == true else { return dismiss() }
        guard let library, (try? MomentLocks.openEverything(in: library.context)) != nil, pattern?.remove() == true else { return }
        preferences?.value.unlockWith = .faceID
        preferences?.value.lockedOpenWithFaceID = false
        dismiss()
    }
}

/// N27: the pad with a Cancel, for one thing that needs the pattern.
struct PatternGate: View {
    let lock: PatternLock
    let title: Text
    var faceID: (() -> Void)?
    var faceIDName = "Face ID"
    let done: (_ opened: Bool) -> Void

    var body: some View {
        VStack(spacing: 0) {
            TitleBar {
                Button { done(false) } label: {
                    Text("Cancel", bundle: .module)
                        .textStyle(.editorCancel)
                        .foregroundStyle(ColorToken.textLink.color)
                        .padding(.horizontal, 20)
                        .frame(minHeight: Size.minimumTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("patternGate.cancel")
            } title: {
                EmptyView()
            }
            .frame(height: 44)
            Spacer(minLength: 16)
            PatternCheckView(lock: lock, title: title, faceID: faceID, faceIDName: faceIDName) { done(true) }
                .padding(.horizontal, 20)
            Spacer(minLength: 16)
            Spacer(minLength: 16)
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
    }
}

/// A row with a tick when it's the one picked.
struct CheckRow: View {
    let title: Text
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                title.textStyle(.rowTitle)
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if isSelected {
                    Icon.glyphCheck.image
                        .resizable()
                        .frame(width: 22, height: 22)
                        .foregroundStyle(ColorToken.textLink.color)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: Size.rowHeight)
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
