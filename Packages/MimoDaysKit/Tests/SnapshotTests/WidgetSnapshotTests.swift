import DesignSystem
import SwiftUI
import Testing
import TestSupport
import UIKit
import WidgetFeature

/// §V6 AA01/AA02: the widgets on a Home Screen, with photos, words only, empty, App Lock and the gallery tile.
@MainActor
@Suite(.tags(.snapshot)) struct WidgetSnapshotTests {
    private let photo = WidgetPayload.Memory(id: UUID(), day: 20_251_121, place: "Paris", kind: .photo, image: "a.jpg")
    private let video = WidgetPayload.Memory(id: UUID(), day: 20_250_308, place: "Paris", kind: .video)
    private let words = WidgetPayload.Memory(id: UUID(), day: 20_240_101, place: nil, kind: .text)

    private var picture: UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 300, height: 240)).image { context in
            let colors = [UIColor(red: 0.62, green: 0.84, blue: 0.76, alpha: 1).cgColor, UIColor(red: 0.37, green: 0.65, blue: 0.56, alpha: 1).cgColor]
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil)!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 300, y: 240), options: [])
        }
    }

    private func onThisDay(_ cover: WidgetPayload.Memory) -> WidgetContent.OnThisDay {
        .memory(WidgetPayload.Day(today: 20_261_121, count: 3, cover: cover))
    }

    private let another: AnotherButton = { $0 }

    @Test func withPhotos() {
        let board = HomeScreen {
            HStack(spacing: 14) {
                Small { OnThisDayWidgetView(content: onThisDay(photo), isMedium: false, image: picture) }
                Small { RandomMemoryWidgetView(content: .memory(photo, canSwap: true), isMedium: false, showsPhotos: true, image: picture, another: another) }
            }
            Medium { RandomMemoryWidgetView(content: .memory(photo, canSwap: true), isMedium: true, showsPhotos: true, image: picture, another: another) }
            HStack(spacing: 14) {
                Small { RandomMemoryWidgetView(content: .memory(words, canSwap: false), isMedium: false, showsPhotos: true, image: nil, another: another) }
                Small { OnThisDayWidgetView(content: .placeholder, isMedium: false, image: nil) }
            }
            Medium { OnThisDayWidgetView(content: onThisDay(photo), isMedium: true, image: picture) }
        }
        assertScreenSnapshots(
            of: board,
            variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge)]
                + SnapshotVariant.languages
        )
    }

    /// Nothing on this day in earlier years: a moment from before (Andrew, 2026-12-02).
    @Test func aMomentFromBefore() {
        let board = HomeScreen {
            HStack(spacing: 14) {
                Small { OnThisDayWidgetView(content: .before(photo, today: 20_261_124), isMedium: false, image: picture) }
                Small { OnThisDayWidgetView(content: .before(video, today: 20_261_124), isMedium: false, image: nil) }
            }
            Medium { OnThisDayWidgetView(content: .before(photo, today: 20_261_124), isMedium: true, image: picture) }
        }
        assertScreenSnapshots(
            of: board,
            variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge)]
                + SnapshotVariant.languages
        )
    }

    /// N14.4 LS01/LS03: Catch, This month and the line over the clock, as iOS tints them on a Lock Screen.
    @Test func lockScreen() {
        let board = LockScreen {
            InlineView(content: .before(photo, today: 20_261_128), date: WidgetContent.date(ofDay: 20_261_128, calendar: .current))
            InlineView(content: .onThisDay(count: 3), date: WidgetContent.date(ofDay: 20_261_121, calendar: .current))
            InlineView(content: .date, date: WidgetContent.date(ofDay: 20_261_121, calendar: .current))
            HStack(spacing: 12) {
                CatchCircularView().frame(width: 72, height: 72)
                ThisMonthRectangularView(content: .moments(12)).frame(width: 172, height: 72)
            }
            HStack(spacing: 12) {
                ThisMonthRectangularView(content: .locked).frame(width: 172, height: 72)
                ThisMonthRectangularView(content: .moments(0)).frame(width: 172, height: 72)
            }
        }
        assertScreenSnapshots(of: board, variants: [SnapshotVariant(.iPhone, .dark)] + SnapshotVariant.languages, fitsSmallScreens: false)
    }

    private static let surpriseStart = Date(timeIntervalSince1970: 1_796_000_000)
    private static let surpriseState = SurpriseActivityAttributes.ContentState(start: surpriseStart, end: surpriseStart.addingTimeInterval(15 * 60))

    /// 12:47 left.
    private func surprise(_ language: String, stale: Bool = false, onDark: Bool = false) -> some View {
        SurpriseActivityView(
            attributes: SurpriseActivityAttributes(promptID: UUID(), language: language), state: Self.surpriseState, isStale: stale,
            onDark: onDark, frozenLeft: 767
        )
        .padding(onDark ? 22 : 16)
        .background(onDark ? Color.black : SurpriseActivityView.background, in: RoundedRectangle(cornerRadius: onDark ? 44 : 24))
        .padding(.horizontal, onDark ? 8 : 12)
    }

    /// N14.5 LA01/LA03: an open surprise on the Lock Screen and in the Dynamic Island held open; out of time, its name.
    @Test func surpriseLiveActivity() {
        assertScreenSnapshots(
            of: LockScreen { surprise("en"); surprise("en", onDark: true); surprise("en", stale: true) },
            variants: [SnapshotVariant(.iPhone, .light)]
        )
    }

    @Test func surpriseLiveActivityLanguages() {
        assertScreenSnapshots(of: LockScreen { surprise("ru"); surprise("ar"); surprise("ja") }, variants: [SnapshotVariant(.iPhone, .light)], fitsSmallScreens: false)
    }

    @Test func wordsEmptyAndLocked() {
        let board = HomeScreen {
            HStack(spacing: 14) {
                Small { OnThisDayWidgetView(content: onThisDay(video), isMedium: false, image: nil) }
                Small { OnThisDayWidgetView(content: .empty, isMedium: false, image: nil) }
            }
            Medium { RandomMemoryWidgetView(content: .memory(video, canSwap: true), isMedium: true, showsPhotos: false, image: nil, another: another) }
            HStack(spacing: 14) {
                Small { OnThisDayWidgetView(content: .locked, isMedium: false, image: nil) }
                Small { RandomMemoryWidgetView(content: .memory(video, canSwap: true), isMedium: false, showsPhotos: false, image: nil, another: another) }
            }
            HStack(spacing: 14) {
                Small { RandomMemoryWidgetView(content: .empty, isMedium: false, showsPhotos: false, image: nil, another: another) }
                Small { RandomMemoryWidgetView(content: .locked, isMedium: false, showsPhotos: false, image: nil, another: another) }
            }
        }
        assertScreenSnapshots(
            of: board,
            variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge)]
                + SnapshotVariant.languages
        )
    }
}

/// A Home Screen wallpaper with widgets laid out as iOS does (170 pt small, 354 pt medium on this iPhone).
private struct HomeScreen<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 14) { content }
            .padding(.top, 76)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(LinearGradient(colors: [Color(red: 0.76, green: 0.66, blue: 0.6), Color(red: 0.55, green: 0.42, blue: 0.4)], startPoint: .top, endPoint: .bottom))
    }
}

private struct Small<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View { WidgetFrame(width: 170) { content } }
}

private struct Medium<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View { WidgetFrame(width: 354) { content } }
}

/// The widget's own shape and background are drawn by iOS; here a stand-in.
private struct WidgetFrame<Content: View>: View {
    let width: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(width: width, height: 170)
            .background(ColorToken.surfaceCard.color)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// A Lock Screen: white, tinted widgets on a dusk wallpaper.
private struct LockScreen<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 18) { content }
            .foregroundStyle(.white)
            .padding(.top, 90)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(LinearGradient(colors: [Color(red: 0.93, green: 0.62, blue: 0.48), Color(red: 0.27, green: 0.16, blue: 0.21)], startPoint: .top, endPoint: .bottom))
    }
}
