import DesignSystem
import SwiftUI

/// Today's header (T02): the wordmark and settings (the Today | Mosaic switch went with the Mosaic to Memories, N28).
struct HomeHeader: View {
    /// iPad landscape's tighter edges (X01).
    var isWide = false
    @Environment(AppRouter.self) private var router

    var body: some View {
        // The wordmark sets the height (T02); the gear hangs a little lower in the corner.
        wordmark
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topTrailing) { settings }
        .padding(.leading, isWide ? 12 : 25)
        .padding(.trailing, isWide ? 8 : 19)
    }

    private var wordmark: some View {
        ZStack {
            Icon.brandWordmark.image.resizable().foregroundStyle(ColorToken.textPrimary.color)
            Icon.brandWordmarkStar.image.resizable().foregroundStyle(ColorToken.actionCoral.color)
        }
        .frame(width: 103.7, height: 33)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: "MimoDays"))
        .accessibilityAddTraits(.isHeader)
    }

    /// The gear hangs a little lower than the wordmark (T02).
    private var settings: some View {
        Button { router.open(.settings) } label: {
            Icon.glyphGear.image
                .resizable()
                .frame(width: 22, height: 22)
                .foregroundStyle(ColorToken.textPrimary.color)
                .frame(width: 40, height: 40)
                .overlay(Circle().strokeBorder(ColorToken.textPrimary.color, lineWidth: 1.3))
                .frame(width: Size.minimumTapTarget, height: Size.minimumTapTarget)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Settings", bundle: .module))
        .accessibilityIdentifier("settings")
        .offset(y: 2)
    }
}
