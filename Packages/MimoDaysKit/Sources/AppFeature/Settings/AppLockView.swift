import DesignSystem
import SwiftUI
import UIKit

/// L02: what covers MimoDays while it's locked. N27 PL04: with the pattern, the pad once Face ID (if asked) is done.
struct AppLockView: View {
    let biometry: AppLock.Biometry
    /// Set when the lock screen waits for the pattern.
    var pattern: PatternLock?
    /// Face ID came first ("Face ID, then pattern").
    var afterFaceID = false
    var patternOpened: () -> Void = {}
    var patternGone: () -> Void = {}
    let unlock: () -> Void

    var body: some View {
        if let pattern {
            VStack(spacing: 0) {
                Spacer(minLength: 24)
                PatternCheckView(
                    lock: pattern,
                    title: Text("MimoDays is locked", bundle: .module, comment: "N27 PL04: the lock screen's title over the pattern"),
                    prompt: afterFaceID && biometry != .passcode
                        ? Text("\(biometry.name) ✓  Now draw your pattern.", bundle: .module, comment: "N27 PL04: Face ID passed, the pattern is next, e.g. 'Face ID ✓  Now draw your pattern.'")
                        : Text("Draw your pattern.", bundle: .module, comment: "N27 PL04: under the title over the dots"),
                    gone: patternGone,
                    opened: patternOpened
                )
                .padding(.horizontal, 20)
                Spacer(minLength: 24)
                Spacer(minLength: 24)
            }
            .frame(maxWidth: .infinity)
            .background(ColorToken.canvas.color.ignoresSafeArea())
        } else {
            faceIDScreen
        }
    }

    private var faceIDScreen: some View {
        VStack(spacing: 0) {
            Spacer()
            Icon.glyphLock.image
                .resizable()
                .frame(width: 30, height: 30)
                .foregroundStyle(ColorToken.textPrimary.color)
                .frame(width: 88, height: 88)
                .background(Circle().fill(ColorToken.accentPeach.color))
                .accessibilityHidden(true)
            Text(verbatim: "MimoDays")
                .textStyle(.displayHeadline)
                .foregroundStyle(ColorToken.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 28)
            Text("Locked", bundle: .module)
                .textStyle(.body)
                .foregroundStyle(ColorToken.textSecondary.color)
                .padding(.top, 6)
            Spacer()
            Button(action: unlock) {
                Text("Unlock with \(biometry.name)", bundle: .module, comment: "The lock screen's button, e.g. 'Unlock with Face ID'")
            }
            .buttonStyle(.primary)
            .accessibilityIdentifier("appLock.unlock")
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity)
        .background(ColorToken.canvas.color.ignoresSafeArea())
    }
}

/// Puts the lock screen in a window above everything, sheets and full-screen covers included.
struct AppLockWindow: UIViewRepresentable {
    let lock: AppLock
    let isLocked: Bool

    func makeUIView(context: Context) -> Anchor { Anchor(lock: lock) }

    func updateUIView(_ view: Anchor, context: Context) {
        view.update(isLocked: isLocked)
    }

    final class Anchor: UIView {
        private let lock: AppLock
        private var window_: UIWindow?
        private var isLocked = false

        init(lock: AppLock) {
            self.lock = lock
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window_ == nil, let scene = window?.windowScene else { return }
            let window = UIWindow(windowScene: scene)
            window.windowLevel = .alert + 1
            let host = UIHostingController(rootView: lockScreen())
            host.view.backgroundColor = .clear
            window.rootViewController = host
            window_ = window
            update(isLocked: isLocked)
        }

        private func lockScreen() -> AnyView {
            AnyView(AppLockScreen(lock: lock).appLanguage())
        }

        func update(isLocked: Bool) {
            self.isLocked = isLocked
            guard let window_ else { return }
            if isLocked {
                // S04's light, dark and contrast choice, as on the app's own window.
                if let main = window {
                    window_.overrideUserInterfaceStyle = main.overrideUserInterfaceStyle
                    if main.traitOverrides.contains(UITraitAccessibilityContrast.self) {
                        window_.traitOverrides.accessibilityContrast = main.traitOverrides.accessibilityContrast
                    } else if window_.traitOverrides.contains(UITraitAccessibilityContrast.self) {
                        window_.traitOverrides.remove(UITraitAccessibilityContrast.self)
                    }
                }
                (window_.rootViewController as? UIHostingController<AnyView>)?.rootView = lockScreen()
                window_.makeKeyAndVisible()
            } else if !window_.isHidden {
                // Only when the lock goes: the vault's window may be the key one.
                window_.isHidden = true
                window?.makeKey()
            }
        }
    }
}

/// The lock screen following the lock: Face ID first, then the pad when the pattern is asked for too.
private struct AppLockScreen: View {
    let lock: AppLock

    var body: some View {
        AppLockView(
            biometry: lock.biometry,
            pattern: lock.waitsForPattern ? lock.pattern : nil,
            afterFaceID: lock.unlockWith.usesFaceID,
            patternOpened: { lock.patternOpened() },
            patternGone: { Task { await lock.patternWent() } },
            unlock: { Task { await lock.unlock() } }
        )
        // R11: gone while away (picked up on coming back), not only at a draw.
        .onChange(of: lock.pattern?.isSet) { _, isSet in
            if isSet != true { Task { await lock.patternWent() } }
        }
    }
}
