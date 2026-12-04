import DesignSystem
import Persistence
import SwiftUI

/// P8.11 II06: a written moment as a tile: paper with its first words in the hand-written face and a coral "T".
/// Without words (not read yet, or a tile too small for them) only the paper and the glyph. P3c MD05: a mood alone
/// is its face on paper of its colour, its few words under it.
struct PaperTileFace: View {
    var excerpt: String?
    var mood: Mood?
    var glyphSize: CGFloat = 16
    /// A day's wide card: the larger hand and more room from its hand-cut edge.
    var isLarge = false

    var body: some View {
        if let mood { moodFace(mood) } else { words }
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
    /// P3c: a mood alone: its face and name on paper of its colour, its few words under the name.
    var mood: Mood?
    var excerptLines = 3

    var body: some View {
        if let mood { moodHero(mood) } else { words }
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
