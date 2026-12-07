import DesignSystem
import Observation
import SwiftUI

/// N27: whether locked moments are open. Drawing the pattern (or Face ID, where allowed) opens them all until
/// MimoDays goes to the background.
@MainActor
@Observable
final class LockSession {
    private(set) var isOpen = false

    func open() { isOpen = true }
    func close() { isOpen = false }
}

extension EnvironmentValues {
    /// The session's `isOpen`, set by the root view; elsewhere (previews, snapshots) locked moments stay covered.
    @Entry var locksOpen = false
}

/// N27 PL07 "Locked / Piece cover": a locked moment in place of its picture: a plain warm fill, a cream disc with the
/// lock. No picture, words, badges or heart.
struct LockedCover: View {
    var discSize: CGFloat = 46

    var body: some View {
        ColorToken.surfaceChip.color
            .overlay {
                Icon.glyphLock.image
                    .resizable()
                    .frame(width: discSize * 0.45, height: discSize * 0.45)
                    .foregroundStyle(ColorToken.textSecondary.color)
                    .frame(width: discSize, height: discSize)
                    .background(Circle().fill(ColorToken.surfaceCard.color))
            }
            .accessibilityElement()
            .accessibilityLabel(Text("Locked moment", bundle: .module, comment: "N27: VoiceOver name of a locked moment's cover"))
    }
}

/// N27 PL08: a locked moment opened while the pattern isn't drawn: its cover in the card's place, then the pad.
/// The right pattern (or Face ID, where Privacy allows it) opens every locked moment until MimoDays goes to the
/// background.
struct LockedMomentPage: View {
    /// N31: a locked collection says its own name.
    var title = Text("Locked moment", bundle: .module, comment: "N27 PL08: title over the pad on a locked moment")
    @Environment(AppLock.self) private var appLock: AppLock?
    @Environment(PrivacyPreferences.self) private var preferences: PrivacyPreferences?

    var body: some View {
        if let appLock, let pattern = appLock.pattern {
            ScrollView {
                VStack(spacing: 0) {
                    LockedCover(discSize: 64)
                        .clipShape(MemoryCardOutline())
                        .overlay { MemoryCardOutline().strokeBorder(ColorToken.mosaicFrame.color, lineWidth: 5) }
                        .frame(width: 150, height: 200)
                        .rotationEffect(.degrees(-3))
                        .padding(.top, 12)
                        .padding(.bottom, 22)
                    PatternCheckView(
                        lock: pattern,
                        title: title,
                        prompt: Text("Draw your pattern to open it.", bundle: .module, comment: "N27 PL08"),
                        faceID: preferences?.value.lockedOpenWithFaceID == true ? { faceID(appLock) } : nil,
                        faceIDName: appLock.biometry.title,
                        opened: { appLock.session.open() }
                    )
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityIdentifier("viewer.locked")
        }
    }

    private func faceID(_ appLock: AppLock) {
        Task {
            let reason = String(appLocalized: "Open locked moments", bundle: .module, comment: "Why Face ID is asked for: to open locked moments (N27)")
            if await appLock.confirm(reason) { appLock.session.open() }
        }
    }
}
