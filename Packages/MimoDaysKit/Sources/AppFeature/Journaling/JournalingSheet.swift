import DesignSystem
import SwiftUI

/// P8.12, P5.1 DD04 v2: back in MimoDays with the suggestion picked in Apple's picker - everything it holds kept at
/// first, each its own moment, a tap leaves one out; or it has nothing to add, or couldn't be opened. `finish` closes
/// the sheet with what comes next.
struct JournalingSheet: View {
    @Bindable var model: JournalingModel
    let finish: (JournalingModel.Next?) -> Void
    @AccessibilityFocusState private var headingFocused: Bool

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BackTitleBar(back: Text("Cancel", bundle: .module)) { finish(nil) }
                .accessibilityIdentifier("journaling.cancel")
            content
        }
        .background(ColorToken.surfaceSheet.color.ignoresSafeArea())
        // Opened once; Try again opens it again.
        .task { if model.phase == .loading, model.pick == nil { await model.start() } }
        // A container of its own: on the bare stack the identifier would replace its buttons' identifiers.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("journaling")
    }

    private var heading: some View {
        Text("Add to MimoDays", bundle: .module, comment: "P8.12 DD04 title: a Journaling Suggestion back in the app")
            .textStyle(.displaySheet)
            .foregroundStyle(ColorToken.textPrimary.color)
            .accessibilityAddTraits(.isHeader)
            .accessibilityFocused($headingFocused)
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .onAppear { headingFocused = true }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            heading
            Spacer()
            HStack(spacing: 10) {
                ProgressView()
                Text("Opening suggestion…", bundle: .module, comment: "P8.12: while the picked Journaling Suggestion is read")
                    .textStyle(.rowCaption)
                    .foregroundStyle(ColorToken.textSecondary.color)
            }
            .frame(maxWidth: .infinity)
            Spacer()
        case .ready:
            ready
        case .unsupported:
            heading
            notice(Text("There's nothing to add from this suggestion.", bundle: .module, comment: "P8.12: the picked suggestion has no photo and no prompt")) {
                Button { finish(.write(prompt: nil)) } label: { Text("Write a moment", bundle: .module) }
                    .buttonStyle(.primary)
                    .accessibilityIdentifier("journaling.write")
                Button { finish(.chooseAgain) } label: {
                    Text("Choose another suggestion", bundle: .module, comment: "P8.12: back to Apple's Journaling Suggestions picker")
                }
                .buttonStyle(.text)
                .accessibilityIdentifier("journaling.chooseAgain")
            }
        case .failed:
            heading
            notice(Text("Couldn't open this suggestion", bundle: .module, comment: "P8.12: the picked suggestion's photos couldn't be read")) {
                Button { Task { await model.start() } } label: { Text("Try again", bundle: .module) }
                    .buttonStyle(.primary)
                    .accessibilityIdentifier("journaling.retry")
            }
        }
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    heading
                    if let pick = model.pick {
                        summary(pick)
                            .padding(.horizontal, 20)
                            .padding(.top, 14)
                    }
                    Group {
                        if model.onlyPrompt {
                            Text("From Journaling Suggestions. Write a moment with this prompt as a hint.", bundle: .module, comment: "P8.12 DD04, a writing prompt")
                        } else {
                            Text("From Journaling Suggestions. Each one you keep becomes its own moment.", bundle: .module, comment: "P5.1 DD04 v2, under the suggestion's day and title")
                        }
                    }
                        .textStyle(.rowCaption)
                        .foregroundStyle(ColorToken.textSecondary.color)
                        .padding(.horizontal, 20)
                        .padding(.top, 4)
                    if model.onlyPrompt, let prompt = model.prompt {
                        promptCard(prompt)
                            .padding(.horizontal, 16)
                            .padding(.top, 18)
                    } else {
                        everything
                    }
                }
                .padding(.bottom, 16)
            }
            Group {
                if model.onlyPrompt {
                    Button { finish(.write(prompt: model.prompt)) } label: { Text("Write a moment", bundle: .module) }
                        .accessibilityIdentifier("journaling.continue")
                } else {
                    // Dimmed with nothing kept.
                    Button { finish(model.next) } label: {
                        Text("Add \(model.count) moments", bundle: .module, comment: "P5.1 DD04 v2: saves each kept item of a Journaling Suggestion as its own moment")
                    }
                    .disabled(model.count == 0)
                    .accessibilityIdentifier("journaling.add")
                }
            }
            .buttonStyle(WizardButtonStyle())
            .padding(.horizontal, Spacing.screenMargin)
            .padding(.bottom, 8)
        }
    }

    /// The photos, videos and Live Photos, the facts of the day, and the prompt a tap away.
    @ViewBuilder
    private var everything: some View {
        if let pick = model.pick {
            if !pick.media.isEmpty {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(pick.media.indices, id: \.self) { tile($0, pick.media[$0]) }
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
            }
            if !pick.facts.isEmpty {
                Text("Also from this day", bundle: .module, comment: "P5.1 DD04 v2: over a Journaling Suggestion's workouts, songs, places, steps and moods")
                    .textStyle(.labelCaps)
                    .foregroundStyle(ColorToken.textSecondary.color)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 20)
                    .padding(.top, 22)
                VStack(spacing: 6) {
                    ForEach(pick.facts.indices, id: \.self) { factRow($0, pick.facts[$0]) }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            if let prompt = model.prompt {
                Button { finish(.write(prompt: prompt)) } label: {
                    HStack(spacing: 6) {
                        Icon.glyphSparkle.image.resizable().frame(width: 16, height: 16).accessibilityHidden(true)
                        Text("Write from its prompt", bundle: .module, comment: "P5.1 DD04 v2: Write a moment with the suggestion's prompt as a hint")
                            .textStyle(TextStyle(.body, size: 15, weight: 800, relativeTo: .subheadline))
                    }
                    .foregroundStyle(ColorToken.textLink.color)
                    .frame(minHeight: Size.minimumTapTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("journaling.prompt")
                .padding(.horizontal, 20)
                .padding(.top, 14)
            }
        }
    }

    /// "Saturday, Nov 21 · Republic Square".
    private func summary(_ pick: JournalingPick) -> some View {
        Group {
            if let date = pick.date {
                Text("\(Text(date, format: .dateTime.weekday(.wide).month(.abbreviated).day())) · \(pick.title)", bundle: .module, comment: "P8.12 DD04: the suggestion's day, then its title")
            } else {
                Text(pick.title)
            }
        }
        .textStyle(TextStyle(.body, size: 14, weight: 700, relativeTo: .subheadline))
        .foregroundStyle(ColorToken.textPrimary.color)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tile(_ index: Int, _ media: JournalingPick.Media) -> some View {
        let isOn = model.keptMedia.contains(index)
        let shape = StripTile.shape(index &* 7 + 1)
        return Button { model.toggleMedia(index) } label: {
            Color(hex: 0xC9B8AA)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let image = model.thumbnails[index] { Image(uiImage: image).resizable().scaledToFill() }
                }
                .clipShape(shape)
                .overlay(alignment: .bottomLeading) {
                    if let badge = badge(index, media) {
                        Text(verbatim: badge)
                            .font(.system(size: 11, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.black.opacity(0.55)))
                            .padding(8)
                    }
                }
                .overlay { SelectionMark(isOn: isOn, shape: shape) }
                .contentShape(Rectangle())
                .environment(\.layoutDirection, .leftToRight)
        }
        .buttonStyle(.plain)
        .accessibilityElement()
        .accessibilityLabel(label(index, media))
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("journaling.asset")
    }

    /// "LIVE", or a video's length, "0:12".
    private func badge(_ index: Int, _ media: JournalingPick.Media) -> String? {
        switch media.kind {
        case .photo: nil
        case .livePhoto: "LIVE"
        case .video: model.durations[index].map { Duration.seconds($0.rounded()).formatted(.time(pattern: .minuteSecond)) }
        }
    }

    private func label(_ index: Int, _ media: JournalingPick.Media) -> Text {
        switch media.kind {
        case .photo: Text("Photo \(index + 1)", bundle: .module, comment: "P8.12 DD04: one of the suggestion's photos, by its place")
        case .video: Text("Video \(index + 1)", bundle: .module, comment: "P5.1 DD04 v2: one of the suggestion's videos, by its place")
        case .livePhoto: Text("Live Photo \(index + 1)", bundle: .module, comment: "P5.1 DD04 v2: one of the suggestion's Live Photos, by its place")
        }
    }

    /// A fact of the day: its glyph, its line and whether it's kept.
    private func factRow(_ index: Int, _ fact: JournalingPick.Fact) -> some View {
        let isOn = model.keptFacts.contains(index)
        return Button { model.toggleFact(index) } label: {
            HStack(spacing: 12) {
                fact.glyph.image
                    .resizable()
                    .frame(width: 18, height: 18)
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .accessibilityHidden(true)
                Text(verbatim: fact.line)
                    .textStyle(TextStyle(.body, size: 15, weight: 700, relativeTo: .subheadline))
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ZStack {
                    Circle().fill(isOn ? ColorToken.actionCoral.color : ColorToken.surfaceCard.color)
                    if isOn {
                        Icon.glyphCheck.image.resizable().frame(width: 13, height: 13).foregroundStyle(.white)
                    } else {
                        Circle().strokeBorder(ColorToken.borderSubtle.color, lineWidth: 1.5)
                    }
                }
                .frame(width: 22, height: 22)
                .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(minHeight: Size.minimumTapTarget)
            .background(FieldBlob().fill(ColorToken.accentPeach.color.opacity(0.45)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("journaling.fact")
    }

    private func promptCard(_ prompt: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Icon.glyphSparkle.image
                .resizable()
                .frame(width: 20, height: 20)
                .foregroundStyle(ColorToken.textPrimary.color)
                .accessibilityHidden(true)
            Text(prompt)
                .textStyle(.handSmall)
                .foregroundStyle(ColorToken.textPrimary.color)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        .background(FieldBlob().fill(ColorToken.accentPeach.color))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("journaling.promptCard")
    }

    private func notice(_ message: Text, @ViewBuilder actions: () -> some View) -> some View {
        VStack(spacing: 14) {
            Spacer()
            message
                .textStyle(.body)
                .foregroundStyle(ColorToken.textSecondary.color)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            Spacer()
            actions()
        }
        .padding(.horizontal, Spacing.screenMargin)
        .padding(.bottom, 8)
    }
}
