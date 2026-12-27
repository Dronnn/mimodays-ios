import DesignSystem
import Foundation
import SwiftUI

/// §V17 LL03: whether this release's What's new is still to show. A new install meets the onboarding pages instead.
struct WhatsNewSettings: Codable, Equatable, Sendable {
    static let release = WhatsNewItem.releases[0].version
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

/// LL03/R03: once, over Today, for someone who used MimoDays before this release. Continue closes it for good.
struct WhatsNewView: View {
    var items = WhatsNewItem.releases[0].items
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
                    ForEach(items, id: \.self) { WhatsNewRow(item: $0) }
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
                Button { StorePage.open(fallback: openURL) } label: {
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

/// One release's page: its version, the month it came out and what it brought.
struct WhatsNewRelease: Sendable {
    let version: String
    let year: Int
    let month: Int
    let items: [WhatsNewItem]
}

/// R03: what each release brought, newest first; the newest is the one shown after an update. P9.3 (§X10): Help keeps
/// every release, back to the first one in the App Store, 1.0.5.
enum WhatsNewItem: CaseIterable {
    case cameraUpright
    case wordsOnVideos, movieSound, privateMoments, lockScreenCamera, moreWaysToTake, looksAndSlowMotion, trimLater, monthsOnTheMosaic
    case shortVideo, yearMovie, everyMoment, mosaicStill, celebrations
    case quickCamera, homeWidgets, wordMoments, fromPhotos, tagsAndMood, thenNow
    case surprises, bothCameras, dayByDay, movies, onlyYours

    static let releases: [WhatsNewRelease] = [
        WhatsNewRelease(version: "1.0.10", year: 2026, month: 12, items: [.cameraUpright]),
        WhatsNewRelease(version: "1.0.9", year: 2026, month: 12, items: [
            .wordsOnVideos, .movieSound, .privateMoments, .lockScreenCamera, .moreWaysToTake, .looksAndSlowMotion, .trimLater, .monthsOnTheMosaic,
        ]),
        WhatsNewRelease(version: "1.0.8", year: 2026, month: 12, items: [.shortVideo, .yearMovie, .everyMoment, .mosaicStill, .celebrations]),
        WhatsNewRelease(version: "1.0.7", year: 2026, month: 11, items: [.quickCamera, .homeWidgets, .wordMoments, .fromPhotos, .tagsAndMood, .thenNow]),
        WhatsNewRelease(version: "1.0.5", year: 2026, month: 11, items: [.surprises, .bothCameras, .dayByDay, .movies, .onlyYours]),
    ]

    /// After an update: the newest release, and the one before it for someone who skipped that one (1.0.10 is a single
    /// fix, days after 1.0.9).
    static func unseen(since seenRelease: String?) -> [WhatsNewItem] {
        releases.prefix(2).prefix { $0.version != seenRelease }.flatMap(\.items)
    }

    var glyph: Icon {
        switch self {
        case .cameraUpright: .glyphCamera
        case .wordsOnVideos: .glyphText
        case .movieSound: .glyphMusic
        case .privateMoments: .glyphLock
        case .lockScreenCamera: .glyphCamera
        case .moreWaysToTake: .glyphMic
        case .looksAndSlowMotion: .glyphLook
        case .trimLater: .glyphScissors
        case .monthsOnTheMosaic: .glyphCalendar
        case .shortVideo: .glyphCamera
        case .yearMovie: .glyphFilm
        case .everyMoment: .glyphPhotos
        case .mosaicStill: .glyphPause
        case .celebrations: .glyphSparkle
        case .quickCamera: .glyphCamera
        case .homeWidgets: .glyphCollection
        case .wordMoments: .glyphNote
        case .fromPhotos: .glyphPhotos
        case .tagsAndMood: .glyphMood
        case .thenNow: .glyphClock
        case .surprises: .glyphBell
        case .bothCameras: .glyphPiP
        case .dayByDay: .glyphCalendar
        case .movies: .glyphFilm
        case .onlyYours: .glyphLock
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .cameraUpright: Self.words("Camera bug fixed", comment: "What's new 1.0.10 row title")
        case .wordsOnVideos: Self.words("Words and stickers on your videos", comment: "What's new 1.0.9 row title")
        case .movieSound: Self.words("More music, more voice", comment: "What's new 1.0.9 row title")
        case .privateMoments: Self.words("Lock what's private", comment: "What's new 1.0.9 row title")
        case .lockScreenCamera: Self.words("The camera on the Lock Screen", comment: "What's new 1.0.9 row title")
        case .moreWaysToTake: Self.words("More ways to take a moment", comment: "What's new 1.0.9 row title")
        case .looksAndSlowMotion: Self.words("Looks and slow motion", comment: "What's new 1.0.9 row title")
        case .trimLater: Self.words("Trim after you take it", comment: "What's new 1.0.9 row title")
        case .monthsOnTheMosaic: Self.words("Jump through the months", comment: "What's new 1.0.9 row title")
        case .shortVideo: Self.words("Even shorter videos", comment: "What's new 1.0.8 row title")
        case .yearMovie: Self.words("Your year as one movie", comment: "What's new 1.0.8 row title")
        case .everyMoment: Self.words("Every moment in movies", comment: "What's new 1.0.8 row title")
        case .mosaicStill: Self.words("The Mosaic can stand still", comment: "What's new 1.0.8 row title")
        case .celebrations: Self.words("Little celebrations", comment: "What's new 1.0.8 row title")
        case .quickCamera: Self.words("The camera in one press", comment: "What's new 1.0.7 row title")
        case .homeWidgets: Self.words("Widgets", comment: "What's new 1.0.7 row title")
        case .wordMoments: Self.words("Moments in words", comment: "What's new 1.0.7 row title")
        case .fromPhotos: Self.words("From your photo library", comment: "What's new 1.0.7 row title")
        case .tagsAndMood: Self.words("Tags and mood", comment: "What's new 1.0.7 row title")
        case .thenNow: Self.words("Then & Now", comment: "What's new 1.0.7 row title")
        case .surprises: Self.words("Surprises", comment: "What's new 1.0.5 (the first version) row title")
        case .bothCameras: Self.words("Both cameras at once", comment: "What's new 1.0.5 (the first version) row title")
        case .dayByDay: Self.words("Your days, one by one", comment: "What's new 1.0.5 (the first version) row title")
        case .movies: Self.words("Movies of your moments", comment: "What's new 1.0.5 (the first version) row title")
        case .onlyYours: Self.words("Only yours", comment: "What's new 1.0.5 (the first version) row title")
        }
    }

    var line: LocalizedStringResource {
        switch self {
        case .cameraUpright: Self.words("On some newer iPhones the camera picture could be on its side. It's upright now. Sorry about that!", comment: "What's new 1.0.10 row: front camera picture sideways on newer iPhones, fixed; a short apology")
        case .wordsOnVideos: Self.words("Text, stickers, confetti and fireworks: in the movie editor, or right on the camera while you film.", comment: "What's new 1.0.9 row: overlays in the editor and on the camera")
        case .movieSound: Self.words("Several songs and voice-overs in one movie, and each clip's sound with smooth fades.", comment: "What's new 1.0.9 row: movie music, voice-overs and sound levels")
        case .privateMoments: Self.words("Lock moments, days and collections with a pattern or Face ID. The hidden vault shows nowhere until you open it.", comment: "What's new 1.0.9 row: locks and the hidden vault")
        case .lockScreenCamera: Self.words("Take a moment without unlocking. It comes into MimoDays when you open it.", comment: "What's new 1.0.9 row: the Lock Screen camera")
        case .moreWaysToTake: Self.words("Hold the shutter to film, keep just your voice, or only one of the two cameras.", comment: "What's new 1.0.9 row: hold to record, voice moments, one camera")
        case .looksAndSlowMotion: Self.words("Old film, warm, black and white and more; slow motion at 120 or 240 fps, and stabilization.", comment: "What's new 1.0.9 row: video looks, slow motion, stabilization")
        case .trimLater: Self.words("Cut a video's ends any time later. Journaling Suggestions bring in everything they hold.", comment: "What's new 1.0.9 row: trim after capture, Journaling Suggestions take everything")
        case .monthsOnTheMosaic: Self.words("A date tab on the Mosaic, and smoother scrolling.", comment: "What's new 1.0.9 row: the Mosaic's date tab, smoother scrolling")
        case .shortVideo: Self.words("A 1, 2, 3 or 5 second button next to 10 s. Pick it in Camera settings.", comment: "What's new 1.0.8 row: the short video button")
        case .yearMovie: Self.words("From New Year's Eve, MimoDays offers your year, one second a day.", comment: "What's new 1.0.8 row: the year movie")
        case .everyMoment: Self.words("Photos and moments in words join movies too.", comment: "What's new 1.0.8 row: movies take every kind of moment")
        case .mosaicStill: Self.words("Playing at once can now be Off.", comment: "What's new 1.0.8 row: the Playing at once setting's Off")
        case .celebrations: Self.words("Confetti for your first steps, fireworks for the big ones.", comment: "What's new 1.0.8 row: celebrations")
        case .quickCamera: Self.words("Open it from the Lock Screen, Control Center, Siri or the Action button.", comment: "What's new 1.0.7 row: ways to open the camera")
        case .homeWidgets: Self.words("On this day and Random memory on your Home Screen.", comment: "What's new 1.0.7 row: the Home Screen widgets")
        case .wordMoments: Self.words("Write a moment when there's nothing to film.", comment: "What's new 1.0.7 row: text moments")
        case .fromPhotos: Self.words("Bring in photos, Live Photos and videos; on a day with no moment, MimoDays offers what you took.", comment: "What's new 1.0.7 row: import from Photos")
        case .tagsAndMood: Self.words("Mark a moment your way and find it again in Search.", comment: "What's new 1.0.7 row: tags and mood")
        case .thenNow: Self.words("Capture the same scene again and see both side by side.", comment: "What's new 1.0.7 row: Then & Now")
        case .surprises: Self.words("At a random time, MimoDays invites you to capture what's happening.", comment: "What's new 1.0.5 row: the surprise notifications")
        case .bothCameras: Self.words("What's in front of you and how you felt, in one moment.", comment: "What's new 1.0.5 row: recording with both cameras")
        case .dayByDay: Self.words("Every moment keeps its day, its place and your note; On this day brings them back.", comment: "What's new 1.0.5 row: memories by day")
        case .movies: Self.words("A week, a month or a trip, made into a movie to keep or share.", comment: "What's new 1.0.5 row: movies")
        case .onlyYours: Self.words("No account and no feed: your moments stay with you.", comment: "What's new 1.0.5 row: privacy")
        }
    }

    private static func words(_ key: String.LocalizationValue, comment: StaticString) -> LocalizedStringResource {
        LocalizedStringResource(key, bundle: .atURL(Bundle.module.bundleURL), comment: comment)
    }
}

/// A hand-cut peach tile with the glyph, then the title and its line; one element to VoiceOver.
struct WhatsNewRow: View {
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

/// P9.3 (§X10 WN02/WN03): Help › What's new, a page for each release, the newest first; swipe for the earlier ones.
struct WhatsNewHistoryView: View {
    @State private var shown: String?

    /// `version`: the page it opens on; the newest when nil.
    init(startingAt version: String? = nil) {
        _shown = State(initialValue: version ?? WhatsNewItem.releases.first?.version)
    }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    private var releases: [WhatsNewRelease] { WhatsNewItem.releases }
    private var index: Int { releases.firstIndex { $0.version == shown } ?? 0 }

    var body: some View {
        VStack(spacing: 0) {
            BackTitleBar(back: Text("Help & about", bundle: .module), title: Text(verbatim: "")) { dismiss() }
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(releases, id: \.version) { release in
                        page(release).containerRelativeFrame(.horizontal)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $shown)
            .scrollIndicators(.hidden)
            pager
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
    }

    private func page(_ release: WhatsNewRelease) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("What's new in \(release.version)", bundle: .module, comment: "Help › What's new (WN02): a release's page title, e.g. 'What's new in 1.0.9'")
                    .textStyle(.displayHeadline)
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 18)
                Text(verbatim: month(release))
                    .textStyle(TextStyle(.body, size: 14, weight: 500, relativeTo: .subheadline))
                    .foregroundStyle(ColorToken.textSecondary.color)
                    .padding(.top, 8)
                VStack(alignment: .leading, spacing: 30) {
                    ForEach(release.items, id: \.self) { WhatsNewRow(item: $0) }
                }
                .padding(.top, 30)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .frame(maxWidth: 402, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityIdentifier("whatsNew.\(release.version)")
    }

    /// "December 2026", in the app's language.
    private func month(_ release: WhatsNewRelease) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let date = calendar.date(from: DateComponents(year: release.year, month: release.month, day: 15)) ?? .now
        return date.formatted(Date.FormatStyle(calendar: calendar).month(.wide).year().locale(locale))
    }

    /// Dots, with the newer and the older release on either side to tap.
    private var pager: some View {
        HStack(spacing: 0) {
            step(by: -1, label: "‹ ")
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                ForEach(releases.indices, id: \.self) { i in
                    Circle()
                        .fill(i == index ? ColorToken.actionCoral.color : ColorToken.borderSubtle.color)
                        .frame(width: 8, height: 8)
                }
            }
            .accessibilityHidden(true)
            Spacer(minLength: 8)
            step(by: 1, label: " ›")
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func step(by offset: Int, label: String) -> some View {
        let target = index + offset
        if releases.indices.contains(target) {
            let version = releases[target].version
            Button {
                withAnimation(.snappy) { shown = version }
            } label: {
                Text(verbatim: offset < 0 ? label + version : version + label)
                    .textStyle(TextStyle(.body, size: 14, weight: 600, relativeTo: .subheadline))
                    .foregroundStyle(ColorToken.textSecondary.color)
                    .frame(minWidth: 80, minHeight: Size.minimumTapTarget, alignment: offset < 0 ? .leading : .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("What's new in \(version)", bundle: .module))
            .accessibilityIdentifier(offset < 0 ? "whatsNew.newer" : "whatsNew.older")
        } else {
            Color.clear.frame(width: 80, height: Size.minimumTapTarget)
        }
    }
}
