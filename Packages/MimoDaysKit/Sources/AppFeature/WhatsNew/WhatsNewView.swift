import DesignSystem
import Foundation
import SwiftUI

/// §V17 LL03: whether this release's What's new is still to show. A new install meets the onboarding pages instead.
struct WhatsNewSettings: Codable, Equatable, Sendable {
    static let release = "1.0.8"
    /// The release whose What's new was shown, or wasn't needed.
    var seenRelease: String?

    var isDue: Bool { seenRelease != Self.release }
}

typealias WhatsNewPreferences = DevicePreference<WhatsNewSettings>

extension DevicePreference<WhatsNewSettings> {
    /// `seen`: the first-launch value, for UI tests that keep nothing between launches.
    static func whatsNew(_ defaults: UserDefaults?, seen: Bool) -> WhatsNewPreferences {
        WhatsNewPreferences(key: "whatsNew", defaults: defaults, initial: WhatsNewSettings(seenRelease: seen ? WhatsNewSettings.release : nil))
    }

    func markSeen() {
        value.seenRelease = WhatsNewSettings.release
    }
}

/// LL03/R03: once, over Today, for someone who used MimoDays before 1.0.8. Continue closes it for good.
struct WhatsNewView: View {
    let onContinue: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("What's new in MimoDays", bundle: .module, comment: "What's new (LL03) title, shown once after an update")
                    .textStyle(.displayHeadline)
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 38)
                VStack(alignment: .leading, spacing: 30) {
                    ForEach(WhatsNewItem.allCases, id: \.self) { WhatsNewRow(item: $0) }
                }
                .padding(.top, 36)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .frame(maxWidth: 402, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 4) {
                // §W1 R03: a quiet link to the App Store's write-review page, never a gate.
                Button { if let review = AppLinks.review { openURL(review) } } label: {
                    Text("Enjoying MimoDays? Rate it on the App Store", bundle: .module, comment: "What's new (R03): the link above Continue, opens the App Store review page")
                        .textStyle(TextStyle(.label, size: 15, weight: 700, lineHeight: 1.2, relativeTo: .subheadline))
                        .foregroundStyle(ColorToken.textLink.color)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: Size.minimumTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("whatsNew.rate")
                Button(action: onContinue) { Text("Continue", bundle: .module) }
                    .buttonStyle(.primary)
                    .accessibilityIdentifier("whatsNew.continue")
            }
                .padding(.horizontal, Spacing.screenMargin)
                .padding(.top, 12)
                .padding(.bottom, 18)
                .frame(maxWidth: 402)
                .frame(maxWidth: .infinity)
                .background(ColorToken.canvas.color.ignoresSafeArea(edges: .bottom))
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
        // A container of its own: an identifier on the bare stack would replace its buttons' identifiers. Modal, so
        // VoiceOver stays out of Today underneath.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("whatsNew")
        .accessibilityAddTraits(.isModal)
    }
}

/// R03: what 1.0.8 brings.
enum WhatsNewItem: CaseIterable {
    case shortVideo, yearMovie, everyMoment, mosaicStill, celebrations

    var glyph: Icon {
        switch self {
        case .shortVideo: .glyphCamera
        case .yearMovie: .glyphFilm
        case .everyMoment: .glyphPhotos
        case .mosaicStill: .glyphPause
        case .celebrations: .glyphSparkle
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .shortVideo: Self.words("Even shorter videos", comment: "What's new 1.0.8 row title")
        case .yearMovie: Self.words("Your year as one movie", comment: "What's new 1.0.8 row title")
        case .everyMoment: Self.words("Every moment in movies", comment: "What's new 1.0.8 row title")
        case .mosaicStill: Self.words("The Mosaic can stand still", comment: "What's new 1.0.8 row title")
        case .celebrations: Self.words("Little celebrations", comment: "What's new 1.0.8 row title")
        }
    }

    var line: LocalizedStringResource {
        switch self {
        case .shortVideo: Self.words("A 1, 2, 3 or 5 second button next to 10 s. Pick it in Camera settings.", comment: "What's new 1.0.8 row: the short video button")
        case .yearMovie: Self.words("From New Year's Eve, MimoDays offers your year, one second a day.", comment: "What's new 1.0.8 row: the year movie")
        case .everyMoment: Self.words("Photos and moments in words join movies too.", comment: "What's new 1.0.8 row: movies take every kind of moment")
        case .mosaicStill: Self.words("Playing at once can now be Off.", comment: "What's new 1.0.8 row: the Playing at once setting's Off")
        case .celebrations: Self.words("Confetti for your first steps, fireworks for the big ones.", comment: "What's new 1.0.8 row: celebrations")
        }
    }

    private static func words(_ key: String.LocalizationValue, comment: StaticString) -> LocalizedStringResource {
        LocalizedStringResource(key, bundle: .atURL(Bundle.module.bundleURL), comment: comment)
    }
}

/// A hand-cut peach tile with the glyph, then the title and its line; one element to VoiceOver.
private struct WhatsNewRow: View {
    let item: WhatsNewItem

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            item.glyph.image
                .resizable()
                .frame(width: 24, height: 24)
                .foregroundStyle(ColorToken.textPrimary.color)
                .frame(width: 48, height: 50)
                .background(GlyphTileBlob().fill(ColorToken.accentPeach.color))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .textStyle(TextStyle(.label, size: 17, weight: 700, lineHeight: 1.2, relativeTo: .headline))
                    .foregroundStyle(ColorToken.textPrimary.color)
                Text(item.line)
                    .textStyle(TextStyle(.label, size: 15, weight: 400, lineHeight: 1.2, relativeTo: .subheadline))
                    .foregroundStyle(ColorToken.textSecondary.color)
            }
            .padding(.top, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}
