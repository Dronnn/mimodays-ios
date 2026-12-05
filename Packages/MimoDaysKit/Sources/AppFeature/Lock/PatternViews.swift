import DesignSystem
import SwiftUI

/// N27 PL02/PL02b/PL03: a new pattern. Pick the grid, draw it, draw it again, read that it can't be recovered,
/// Set pattern. `done` gets the pattern once it's set, nil on Cancel.
struct PatternSetupView: View {
    let done: (Pattern?) -> Void

    @State private var grid: Int
    @State private var first: [Int]?

    /// `first`: drawn once already, for snapshots of PL03.
    init(grid: Int = 3, first: [Int]? = nil, done: @escaping (Pattern?) -> Void) {
        self.done = done
        _grid = State(initialValue: grid)
        _first = State(initialValue: first)
    }
    @State private var matches = false
    @State private var message: Text?

    var body: some View {
        VStack(spacing: 0) {
            TitleBar {
                Button {
                    if first != nil {
                        withAnimation(.snappy) { reset() }
                    } else {
                        done(nil)
                    }
                } label: {
                    (first == nil ? Text("Cancel", bundle: .module) : Text("Back", bundle: .module))
                        .textStyle(.editorCancel)
                        .foregroundStyle(ColorToken.textLink.color)
                        .padding(.horizontal, 20)
                        .frame(minHeight: Size.minimumTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("patternSetup.cancel")
            } title: {
                Text("New pattern", bundle: .module, comment: "N27 PL02: title of the screen where a pattern is set")
                    .textStyle(.editorTitle)
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
            }
            .frame(height: 44)
            ScrollView {
                VStack(spacing: 0) {
                    Group {
                        if first == nil {
                            Text("Draw your pattern", bundle: .module, comment: "N27 PL02: heading over the dots")
                        } else {
                            Text("Draw it again", bundle: .module, comment: "N27 PL03: heading over the dots, the second time")
                        }
                    }
                    .textStyle(.displaySheet)
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .multilineTextAlignment(.center)
                    .padding(.top, 20)
                    (message ?? subtitle)
                        .textStyle(.sheetBody)
                        .foregroundStyle(message == nil ? ColorToken.textSecondary.color : ColorToken.textDestructive.color)
                        .multilineTextAlignment(.center)
                        .padding(.top, 8)
                        .accessibilityIdentifier("patternSetup.message")
                    if first == nil {
                        SegmentedControl(selection: $grid, options: Pattern.grids) { grid in
                            Text("\(grid) × \(grid)", bundle: .module, comment: "N27 PL02: a grid size, e.g. '3 × 3'")
                        }
                        .padding(.horizontal, 26)
                        .padding(.top, 22)
                        .accessibilityIdentifier("patternSetup.grid")
                    }
                    PatternPad(grid: grid, drawn: drawn)
                        .id(grid)
                        .frame(maxWidth: first == nil ? 320 : 300)
                        .padding(.horizontal, 40)
                        .padding(.top, first == nil ? 26 : 22)
                    if first == nil {
                        Text("Bigger grids are harder to guess.", bundle: .module, comment: "N27 PL02: under the dots")
                            .textStyle(.sheetBody)
                            .foregroundStyle(ColorToken.textSecondary.color)
                            .multilineTextAlignment(.center)
                            .padding(.top, 22)
                    } else {
                        NoRecoveryCard()
                            .padding(.horizontal, 20)
                            .padding(.top, 24)
                    }
                }
                .padding(.bottom, 24)
                .frame(maxWidth: 440)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            if first != nil {
                Button {
                    if let first { done(Pattern(grid: grid, dots: first)) }
                } label: {
                    Text("Set pattern", bundle: .module, comment: "N27 PL03: the button that keeps the new pattern")
                }
                .buttonStyle(.primary)
                .disabled(!matches)
                .opacity(matches ? 1 : 0.5)
                .accessibilityIdentifier("patternSetup.set")
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
        .animation(.snappy, value: first == nil)
    }

    private var subtitle: Text {
        if first == nil {
            Text("Join at least 4 dots in one line.", bundle: .module, comment: "N27 PL02: under 'Draw your pattern'")
        } else if matches {
            Text("Same pattern. Set it below.", bundle: .module, comment: "N27 PL03: the second drawing matched the first")
        } else {
            Text("To be sure you remember it.", bundle: .module, comment: "N27 PL03: under 'Draw it again'")
        }
    }

    private func drawn(_ dots: [Int]) -> PatternPad.Outcome {
        guard let first else {
            guard Pattern(grid: grid, dots: dots).isLongEnough else {
                message = Text("Join at least 4 dots.", bundle: .module, comment: "N27 PL02: the drawn line was too short")
                return .rejected
            }
            message = nil
            withAnimation(.snappy) { self.first = dots }
            return .accepted
        }
        if dots == first {
            message = nil
            matches = true
            return .accepted
        }
        matches = false
        message = Text("Not the same. Draw it as before.", bundle: .module, comment: "N27 PL03: the second drawing didn't match the first")
        return .rejected
    }

    private func reset() {
        first = nil
        matches = false
        message = nil
    }
}

/// N27 §H0c "Pattern / Warning card": a forgotten pattern can't be recovered.
struct NoRecoveryCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No one can get it back", bundle: .module, comment: "N27 PL03: the warning card's title")
                .textStyle(TextStyle(.body, size: 16.5, weight: 800, relativeTo: .headline))
                .foregroundStyle(ColorToken.textDestructive.color)
            Text(
                "Forget your pattern and your locked moments and the vault stay closed for good. MimoDays has no account and can't reset it.",
                bundle: .module, comment: "N27 PL03: the warning card's text"
            )
            .textStyle(.sheetBody)
            .foregroundStyle(ColorToken.textPrimary.color)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HandCutCard(cornerRadius: 18, wobble: 2).fill(ColorToken.accentPeach.color.opacity(0.55)))
        .overlay(HandCutCard(cornerRadius: 18, wobble: 2).stroke(ColorToken.actionCoral.color.opacity(0.5), lineWidth: 2))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("patternSetup.warning")
    }
}

/// N27 PL04/PL05/PL05b/PL08: draw the pattern to go on. Wrong: red, a shake and "Not this one". After five wrong
/// tries the pad dims and counts down. `faceID` adds the "Use Face ID" link where the person allowed it.
struct PatternCheckView: View {
    let lock: PatternLock
    let title: Text
    var prompt: Text = Text("Draw your pattern.", bundle: .module, comment: "N27 PL04: under the title over the dots")
    var faceID: (() -> Void)?
    var faceIDName = "Face ID"
    let opened: () -> Void

    @State private var isWrong = false

    var body: some View {
        VStack(spacing: 0) {
            title
                .textStyle(.displaySheet)
                .foregroundStyle(ColorToken.textPrimary.color)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                line(at: context.date)
                    .textStyle(.sheetBody)
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)
                    .accessibilityIdentifier("patternCheck.message")
                    .onChange(of: context.date) { lock.waitEnded() }
            }
            PatternPad(grid: lock.grid ?? 3, isEnabled: lock.waitUntil == nil) { dots in
                switch lock.check(dots) {
                case .right:
                    isWrong = false
                    opened()
                    return .accepted
                case .wrong, .waiting:
                    isWrong = true
                    return .rejected
                }
            }
            .frame(maxWidth: 320)
            .padding(.horizontal, 40)
            .padding(.top, 28)
            if let faceID {
                Button(action: faceID) {
                    Text("Use \(faceIDName)", bundle: .module, comment: "N27 PL08: the link under the dots, e.g. 'Use Face ID'")
                        .textStyle(.reviewRetake)
                        .foregroundStyle(ColorToken.textLink.color)
                        .frame(minHeight: Size.minimumTapTarget)
                        .padding(.horizontal, 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 18)
                .accessibilityIdentifier("patternCheck.faceID")
            }
        }
    }

    private func line(at date: Date) -> some View {
        if let until = lock.waitUntil, until > date {
            let left = Duration.seconds(until.timeIntervalSince(date).rounded(.up))
            return Text("Too many tries. Try again in \(left.formatted(.time(pattern: .minuteSecond))).", bundle: .module, comment: "N27 PL05b: the pad waits, e.g. '…in 0:30.'")
                .foregroundStyle(ColorToken.textSecondary.color)
        }
        if isWrong {
            return Text("Not this one. Try again.", bundle: .module, comment: "N27 PL05: a wrong pattern")
                .foregroundStyle(ColorToken.textDestructive.color)
        }
        return prompt.foregroundStyle(ColorToken.textSecondary.color)
    }
}
