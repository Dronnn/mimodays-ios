import DesignSystem
import Persistence
import SwiftUI

/// P8.11 II06: a written moment as a tile: paper with its first words in the hand-written face and a coral "T".
/// Without words (not read yet, or a tile too small for them) only the paper and the glyph. P3c MD05: a mood alone
/// is its face on paper of its colour, its few words under it. P2.3 §X1 VN05: a voice note alone is paper with a coral
/// play disc and a waveform, its few words under them.
struct PaperTileFace: View {
    var excerpt: String?
    var face: PaperFace?
    var glyphSize: CGFloat = 16
    /// A day's wide card: the larger hand and more room from its hand-cut edge.
    var isLarge = false

    var body: some View {
        switch face {
        case let .mood(mood): moodFace(mood)
        case .voice: voiceFace
        case nil: words
        }
    }

    private var voiceFace: some View {
        ColorToken.surfaceCard.color
            .overlay {
                GeometryReader { geometry in
                    let side = min(geometry.size.width, geometry.size.height)
                    VStack(alignment: .leading, spacing: isLarge ? 10 : 6) {
                        VoiceMark(height: max(14, side * (isLarge ? 0.2 : 0.24)))
                        if let excerpt, side >= 70 {
                            Text(excerpt)
                                .textStyle(isLarge ? .dayCaption : .paperTile)
                                .foregroundStyle(ColorToken.textPrimary.color)
                                .lineLimit(2)
                                .minimumScaleFactor(0.8)
                        }
                    }
                    .padding(isLarge ? 24 : 10)
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: excerpt == nil || side < 70 ? .center : .leading)
                }
            }
            .accessibilityHidden(true)
    }

    private func moodFace(_ mood: Mood) -> some View {
        mood.face.paper
            .overlay {
                GeometryReader { geometry in
                    let side = min(geometry.size.width, geometry.size.height)
                    VStack(spacing: isLarge ? 10 : 4) {
                        MoodFace(mood.face)
                            .frame(width: side * (excerpt == nil || side < 70 ? 0.58 : 0.46))
                        if let excerpt, side >= 70 {
                            Text(excerpt)
                                .textStyle(isLarge ? .dayCaption : .paperTile)
                                // Plum on the light paper in both appearances.
                                .foregroundStyle(MoodFace.ink)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .minimumScaleFactor(0.8)
                        }
                    }
                    .padding(isLarge ? 20 : 8)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                }
            }
            .accessibilityHidden(true)
    }

    private var words: some View {
        let inset: CGFloat = isLarge ? 28 : 12
        return ColorToken.surfaceCard.color
            .overlay(alignment: .topLeading) {
                if let excerpt {
                    Text(excerpt)
                        .textStyle(isLarge ? .dayCaption : .paperTile)
                        .foregroundStyle(ColorToken.textPrimary.color)
                        .padding(.horizontal, inset)
                        .padding(.top, inset + 2)
                        .padding(.bottom, glyphSize + inset + 2)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .minimumScaleFactor(0.8)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Icon.glyphText.image
                    .resizable()
                    .frame(width: glyphSize, height: glyphSize)
                    .foregroundStyle(ColorToken.actionCoral.color)
                    .padding(isLarge ? 26 : 10)
            }
            .accessibilityHidden(true)
    }
}

/// P8.11: Today's hero for a written moment: paper with the caption in coral and the first words, leaving the bottom
/// to the hero's own place and time.
struct PaperHero: View {
    var title: String?
    var excerpt: String?
    /// P3c: a mood alone: its face and name on paper of its colour, its few words under the name. P2.3: a voice note
    /// alone: the play disc and waveform, its few words under them.
    var face: PaperFace?
    var excerptLines = 3

    var body: some View {
        switch face {
        case let .mood(mood): moodHero(mood)
        case .voice: voiceHero
        case nil: words
        }
    }

    private var voiceHero: some View {
        ColorToken.surfaceCard.color
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 12) {
                    VoiceMark(height: 44)
                    if let excerpt {
                        Text(excerpt)
                            .textStyle(.dayCaption)
                            .foregroundStyle(ColorToken.textPrimary.color)
                            .lineLimit(excerptLines)
                    }
                }
                .padding(.horizontal, 26)
                .padding(.top, 30)
                .padding(.trailing, 60)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
            .accessibilityHidden(true)
    }

    private func moodHero(_ mood: Mood) -> some View {
        mood.face.paper
            .overlay(alignment: .topLeading) {
                HStack(alignment: .center, spacing: 16) {
                    MoodFace(mood.face)
                        .frame(width: 84, height: 84)
                    VStack(alignment: .leading, spacing: 4) {
                        mood.name
                            .textStyle(.displaySection)
                            .foregroundStyle(MoodFace.ink)
                            .lineLimit(1)
                        if let excerpt {
                            Text(excerpt)
                                .textStyle(.dayCaption)
                                .foregroundStyle(MoodFace.ink)
                                .lineLimit(excerptLines)
                        }
                    }
                }
                .padding(.horizontal, 26)
                .padding(.top, 30)
                .padding(.trailing, 60)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
            .accessibilityHidden(true)
    }

    private var words: some View {
        ColorToken.surfaceCard.color
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 6) {
                    if let title {
                        Text(title)
                            .textStyle(.viewerPlace)
                            .foregroundStyle(ColorToken.textLink.color)
                            .lineLimit(1)
                    }
                    if let excerpt {
                        Text(excerpt)
                            .textStyle(.dayCaption)
                            .foregroundStyle(ColorToken.textPrimary.color)
                            .lineLimit(excerptLines)
                    }
                }
                .padding(.horizontal, 26)
                .padding(.top, 30)
                .padding(.trailing, 90)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
            .accessibilityHidden(true)
    }
}

/// §X1 VN04/VN05: a coral play disc and a plum waveform beside it, the mark of a voice note alone. `height` is the
/// disc's; the bars follow a fixed pattern (a tile doesn't read the audio).
struct VoiceMark: View {
    var height: CGFloat
    /// How far it has played, 0...1: the bars so far turn coral.
    var progress: Double = 0
    var isPlaying = false
    var bars = 10
    /// The waveform takes the width it's given instead of its own.
    var fills = false

    static let pattern: [Float] = [0.35, 0.7, 0.5, 0.95, 0.6, 0.8, 0.4, 1, 0.55, 0.75, 0.45, 0.85, 0.6, 0.9, 0.5, 0.7, 0.4, 0.8, 0.55, 0.65]

    var body: some View {
        HStack(spacing: height * 0.25) {
            ZStack {
                Circle().fill(ColorToken.actionCoral.color)
                (isPlaying ? Icon.glyphPause : .glyphPlay).image
                    .resizable()
                    .scaledToFit()
                    .frame(width: height * 0.42, height: height * 0.42)
                    .foregroundStyle(ColorToken.textOnCoral.color)
            }
            .frame(width: height, height: height)
            WaveformBars(
                levels: (0 ..< bars).map { Self.pattern[$0 % Self.pattern.count] }, count: bars,
                filled: Int((progress * Double(bars)).rounded()), minHeight: 3, maxHeight: height * 0.9, rest: ColorToken.textPrimary.color
            )
            .frame(width: fills ? nil : CGFloat(bars) * max(5, height * 0.2), height: height)
            .frame(maxWidth: fills ? .infinity : nil)
        }
    }
}
