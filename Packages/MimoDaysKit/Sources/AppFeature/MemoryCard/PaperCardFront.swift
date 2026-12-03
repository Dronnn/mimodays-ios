import Core
import DesignSystem
import Persistence
import SwiftUI

/// P8.11 II04: a written moment's front. Paper in the card's outline: the caption in coral, the words in the
/// hand-written face as far as they fit, the day, time and place at the bottom; the corner turns it to the whole text.
struct PaperCardFront: View {
    let moment: ViewerMoment
    let size: CGSize
    let cornerOnRight: Bool
    let actions: MemoryCardActions

    var body: some View {
        Group {
            if let mood = moment.paperMood { moodSide(mood) } else { wordsSide }
        }
        .overlay(alignment: .topTrailing) {
            Icon.markStarSolo.image
                .resizable()
                .frame(width: 20, height: 20.6)
                .foregroundStyle(ColorToken.actionCoral.color)
                .padding(.top, 22)
                .padding(.trailing, 22)
                .accessibilityHidden(true)
        }
        .overlay(alignment: .bottomTrailing) {
            MemoryCardFlipCorner()
                .scaleEffect(x: cornerOnRight ? 1 : -1)
                .padding(.trailing, 7)
                .padding(.bottom, 10)
        }
        .clipShape(MemoryCardOutline())
        .overlay { MemoryCardOutline().strokeBorder(ColorToken.borderSubtle.color, lineWidth: 3).allowsHitTesting(false) }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("Read moment", bundle: .module), actions.flip)
        // Only where there is one, as on the photo and video cards.
        .accessibilityActions {
            if actions.canStep(1) {
                Button { actions.step(1) } label: { Text("Next moment", bundle: .module) }
            }
            if actions.canStep(-1) {
                Button { actions.step(-1) } label: { Text("Previous moment", bundle: .module) }
            }
        }
        .accessibilityIdentifier("card.readMoment")
    }

    /// P3c MD04: a mood alone. Its face large on paper of its colour, its name, the few words and the tags under it.
    private func moodSide(_ mood: Mood) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            MoodFace(mood.face)
                .frame(width: min(size.width * 0.42, 150))
            mood.name
                .textStyle(.displayTitle)
                .foregroundStyle(MoodFace.ink)
                .padding(.top, 18)
            if let title = moment.title {
                Text(title)
                    .textStyle(.paperExcerpt)
                    .foregroundStyle(MoodFace.ink)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.top, 8)
            }
            if !moment.tags.isEmpty {
                Text(verbatim: TagList.text(moment.tags))
                    .textStyle(.reviewChip)
                    .foregroundStyle(ColorToken.actionCoral.color)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.top, 10)
            }
            Spacer(minLength: 16)
            footer
                .textStyle(.viewerMeta)
                .foregroundStyle(MoodFace.ink.opacity(0.7))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 40)
        }
        .padding(.horizontal, 22)
        .padding(.top, 26)
        .padding(.bottom, 30)
        .frame(width: size.width, height: size.height)
        .background(mood.face.paper)
    }

    private var wordsSide: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title = moment.title {
                Text(title)
                    .textStyle(.viewerPlace)
                    .foregroundStyle(ColorToken.textLink.color)
                    .lineLimit(2)
                    .padding(.trailing, 30)
            }
            Text(moment.note ?? "")
                .textStyle(.paperExcerpt)
                .foregroundStyle(ColorToken.textPrimary.color)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                // As much as fits, then "…"; the back has it all.
                .truncationMode(.tail)
            footer
                .textStyle(.viewerMeta)
                .foregroundStyle(ColorToken.textSecondary.color)
                .lineLimit(2)
                .padding(.trailing, 40)
        }
        .padding(.horizontal, 22)
        .padding(.top, 26)
        .padding(.bottom, 30)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(ColorToken.surfaceCard.color)
    }

    /// "Sat, Nov 21 · 2:37 PM · Yerevan", in the moment's own time zone.
    private var footer: Text {
        var day = Date.FormatStyle().weekday(.abbreviated).month(.abbreviated).day()
        day.timeZone = moment.captured.timeZone
        var time = Date.FormatStyle(date: .omitted, time: .shortened)
        time.timeZone = moment.captured.timeZone
        let when = Text("\(Text(moment.captured.instant, format: day)) · \(Text(moment.captured.instant, format: time))", bundle: .module)
        guard let place = moment.place else { return when }
        return Text("\(when) · \(place)", bundle: .module)
    }
}
