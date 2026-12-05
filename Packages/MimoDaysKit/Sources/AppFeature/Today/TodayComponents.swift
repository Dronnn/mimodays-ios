import Core
import DesignSystem
import Persistence
import SwiftUI

/// `Surprise / Ribbon` (T02-T07): the mint oval with an apricot star. It hugs its words; with an action
/// (Open, Resume, Turn on), or T04's long line, it spans the width, and an action sits on a cream pill at the end.
struct SurpriseRibbon: View {
    let status: SurpriseStatus
    let now: Date
    let action: () -> Void
    @Environment(\.calendar) private var calendar

    var body: some View {
        HStack(spacing: 10) {
            Icon.markStarSmall.image
                .resizable()
                .frame(width: 16, height: 16.5)
                .foregroundStyle(ColorToken.accentApricot.color)
                .accessibilityHidden(true)
            words
                .textStyle(isLong ? .handSmall : .hand)
                .foregroundStyle(ColorToken.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
                // The words fill the row up to the action, which never wraps.
                .frame(maxWidth: isWide ? .infinity : nil, alignment: .leading)
            if let actionTitle {
                Button(action: action) {
                    Text(actionTitle)
                        .textStyle(.ribbonAction)
                        .foregroundStyle(ColorToken.textLink.color)
                        .fixedSize()
                        .padding(.horizontal, 16)
                        .frame(minHeight: 30)
                        .background(ReviewChipBlob().fill(ColorToken.surfaceCard.color))
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, -7)
                .accessibilityIdentifier("today.ribbon.action")
            }
        }
        .padding(.leading, isWide ? 16 : 21)
        .padding(.trailing, actionTitle == nil ? (isWide ? 16 : 25) : 12)
        .padding(.vertical, 5)
        .frame(minHeight: isWide ? 40 : 32)
        .frame(maxWidth: isWide ? .infinity : nil, alignment: .leading)
        .background(RibbonBlob().fill(ColorToken.accentMint.color))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("today.ribbon")
    }

    private var isWide: Bool { actionTitle != nil || isLong }

    /// A whole sentence rather than a few words: smaller, across the width.
    private var isLong: Bool {
        switch status {
        case .passed, .focus: true
        default: false
        }
    }

    /// P8.7 (FF02): "A little later · Your surprise will be back today." on one line.
    private var words: Text {
        switch status {
        case .later: Text(message) + Text(verbatim: " · ") + Text(resource("Your surprise will be back today."))
        // N14.6 FO03: iOS doesn't tell which Focus it is.
        case .focus: Text(message) + Text(verbatim: " · ") + Text(LocalizedStringResource(
            "Surprises are quiet until it ends.", bundle: .atURL(Bundle.module.bundleURL), comment: "N14.6 FO03: Today's ribbon after Focus is on"
        ))
        default: Text(message)
        }
    }

    private var message: LocalizedStringResource {
        switch status {
        case .onItsWay: resource("Your next surprise is on its way")
        case .ready: resource("A surprise moment is ready")
        case .passed: resource("That surprise has passed. Catch a moment anyway?")
        case .paused(nil): resource("Surprises are paused")
        case let .paused(until?): pausedUntil(until)
        case .off: resource("Turn on little surprises")
        case .later: resource("A little later")
        case .retryFailed(.noTime): resource("No time left for another surprise today.")
        case .retryFailed(.failed): resource("Couldn't set the reminder.")
        case .focus: LocalizedStringResource("Focus is on", bundle: .atURL(Bundle.module.bundleURL), comment: "N14.6 FO03: Today's ribbon while a Focus with Pause surprises is on")
        }
    }

    private var actionTitle: LocalizedStringResource? {
        switch status {
        case .ready: resource("Open")
        case .paused: resource("Resume")
        case .off: resource("Turn on")
        case .onItsWay, .passed, .later, .retryFailed, .focus: nil
        }
    }

    /// The pause ends at the start of `until`: "tomorrow", a weekday within the week, or a date.
    private func pausedUntil(_ until: Date) -> LocalizedStringResource {
        let today = calendar.startOfDay(for: now)
        let days = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: until)).day ?? 0
        if days <= 1 { return resource("Surprises are paused until tomorrow") }
        let day = days < 7
            ? until.formatted(.dateTime.weekday(.wide).locale(AppLanguage.shared.locale))
            : until.formatted(.dateTime.month(.abbreviated).day().locale(AppLanguage.shared.locale))
        return LocalizedStringResource("Surprises are paused until \(day)", bundle: .atURL(Bundle.module.bundleURL))
    }

    private func resource(_ key: String.LocalizationValue) -> LocalizedStringResource {
        LocalizedStringResource(key, bundle: .atURL(Bundle.module.bundleURL))
    }
}

/// `Recent / Thumb`: a moment's thumbnail in one of four hand-cut shapes.
struct StripTile: View {
    struct Style {
        var shape: AnyShape
        var size: CGSize
        var lift: CGFloat
    }

    static let styles = [
        Style(shape: AnyShape(StripBlobA()), size: CGSize(width: 98.6, height: 84.4), lift: 0),
        Style(shape: AnyShape(StripBlobB()), size: CGSize(width: 89.9, height: 81.1), lift: 0),
        Style(shape: AnyShape(StripBlobC()), size: CGSize(width: 98.4, height: 83.6), lift: 1),
        Style(shape: AnyShape(StripBlobD()), size: CGSize(width: 86, height: 84.5), lift: 2),
    ]

    /// One of the four hand-cut shapes, picked from `seed` so a tile keeps its shape (Andrew, 2026-11-16: Memories and
    /// the iPad's month grid are cut like the strip, never plain rounded squares).
    static func shape(_ seed: Int) -> AnyShape {
        styles[(seed & Int.max) % styles.count].shape
    }

    /// By the moment's capture time, mixed so neighbours differ: the same on every launch and in every test.
    static func shape(_ captured: Date) -> AnyShape {
        shape(Int(captured.timeIntervalSince1970) &* 2_654_435_761 >> 16)
    }

    /// The strip's soft shadow under a hand-cut tile.
    static func shadow(_ shape: AnyShape) -> some View {
        shape.fill(Color(hex: 0xC9B8AA)).shadow(color: Color(hex: 0x4B2938).opacity(0.1), radius: 3, y: 2)
    }

    let image: UIImage?
    let style: Style
    /// H.9: a video tile plays.
    var id: UUID?
    var isVideo = false
    /// P8.11: a written moment's words on paper instead of a picture.
    var paper: String??
    /// P3c: a mood alone shows its face.
    var paperFace: PaperFace?
    /// N27 PL07: locked, the pattern not drawn yet.
    var isCovered = false

    var body: some View {
        Color(hex: 0xC9B8AA)
            .overlay {
                if isCovered {
                    LockedCover(discSize: 30)
                } else if let paper {
                    PaperTileFace(excerpt: paper.map { String($0.prefix(TextMoment.tileExcerptLimit)) }, face: paperFace)
                } else if let image {
                    Image(uiImage: image).filling()
                }
            }
            .frame(width: style.size.width, height: style.size.height)
            .tileMotion(id ?? UUID(), isVideo: isVideo && id != nil && !isCovered, still: isCovered ? nil : image)
            .clipShape(style.shape)
            .background(Self.shadow(style.shape))
            .offset(y: -style.lift)
            .accessibilityElement()
            .accessibilityAddTraits(.isImage)
    }
}

/// T06: an earlier year's moment in the hero's cream frame, with "One year ago · 3 moments".
struct OnThisDayCard: View {
    let image: UIImage?
    /// A written cover is paper with its words, as the hero shows it (plan-4 P0.7).
    var paper: PaperHero?
    let caption: Text

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            HeroBlob()
                .fill(ColorToken.mediaFrame.color)
                .overlay { HeroBlob().stroke(ColorToken.mediaFrame.color, lineWidth: 9) }
                .shadow(color: Color(hex: 0x4B2938).opacity(0.14), radius: 7, y: 4)
            Color(hex: 0x9C8573)
                .overlay {
                    if let paper { paper } else if let image { Image(uiImage: image).filling() }
                }
                .overlay(alignment: .bottom) {
                    // Paper takes no shade: its caption is dark.
                    if paper == nil {
                        LinearGradient(colors: [.clear, Color(hex: 0x221821).opacity(0.5)], startPoint: .top, endPoint: .bottom)
                            .frame(maxHeight: .infinity)
                            .padding(.top, 60)
                    }
                }
                .clipShape(HeroBlob())
            caption
                .textStyle(.hand)
                .foregroundStyle(paper == nil ? Color.white : ColorToken.textSecondary.color)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .padding(.leading, 22)
                .padding(.bottom, 28)
        }
        .aspectRatio(362 / 200, contentMode: .fit)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .combine)
        // The paper's words are hidden from VoiceOver; the card says them.
        .accessibilityLabel(paperWords.map { Text(verbatim: $0 + ", ") + caption } ?? caption)
    }

    private var paperWords: String? {
        guard let paper else { return nil }
        let words = [paper.title, paper.excerpt].compactMap(\.self).joined(separator: ", ")
        return words.isEmpty ? nil : words
    }
}
