import DesignSystem
import SwiftUI

/// N16 TT03/TT04: "♡ Leave a tip" at the very end of Today and Movies, in the Add a moment chip's style; opens
/// Settings › Donations. Always there (Andrew, 2026-12-02).
struct LeaveTipChip: View {
    let id: String
    @Environment(AppRouter.self) private var router

    var body: some View {
        Button { router.open(.donations) } label: {
            HStack(spacing: 4) {
                Icon.glyphHeart.image
                    .resizable()
                    .frame(width: 14, height: 14)
                    .foregroundStyle(ColorToken.actionCoral.color)
                    .accessibilityHidden(true)
                Text("Leave a tip", bundle: .module, comment: "N16: the chip at the end of Today and Movies, opens Donations")
                    .textStyle(.reviewChip)
                    .foregroundStyle(ColorToken.textPrimary.color)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 30)
            .background(ReviewChipBlob().fill(ColorToken.surfaceChip.color))
            .frame(minHeight: Size.minimumTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

/// N16 TT01: "Made by one person" at the end of Today; Leave a tip opens Donations, Not now puts it away.
struct TipSuggestionCard: View {
    let putAway: () -> Void
    @Environment(AppRouter.self) private var router

    var body: some View {
        SuggestionCard(
            title: Text("Made by one person", bundle: .module, comment: "N16: the tip card's title on Today"),
            summary: Text("If MimoDays brings you joy, you can leave a tip.", bundle: .module, comment: "N16: the tip card's line on Today"),
            id: "today.tip",
            action: Text("Leave a tip", bundle: .module),
            make: {
                putAway()
                router.open(.donations)
            },
            dismiss: putAway
        )
    }
}

/// N16 TT02: "Made with MimoDays · Leave a tip" under Export ready's buttons; the link opens Donations.
struct MadeWithLine: View {
    @Environment(AppRouter.self) private var router

    var body: some View {
        Button { router.open(.donations) } label: {
            Text("Made with MimoDays · \(Text("Leave a tip", bundle: .module).foregroundStyle(ColorToken.textLink.color).fontWeight(.semibold))", bundle: .module, comment: "N16: under Export ready; the argument is the Leave a tip link")
                .textStyle(.noteMeta)
                .foregroundStyle(ColorToken.textSecondary.color)
                .multilineTextAlignment(.center)
                .frame(minHeight: Size.minimumTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("ready.tip")
    }
}
