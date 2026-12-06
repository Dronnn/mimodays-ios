import DesignSystem
import SwiftUI

/// N27 PL02/PL02b/PL03: a new pattern. Pick the grid and draw it; the page slides away and "Draw it again" slides
/// in; drawn the same, it slides on to the pattern with the warning and Save (Andrew, 2026-12-05: a right second
/// drawing used to leave the line there with nothing to say what came next). `done` gets the pattern once it's saved,
/// nil on Cancel.
struct PatternSetupView: View {
    let done: (Pattern?) -> Void

    enum Step: Hashable {
        case draw, again, ready
    }

    @State private var grid: Int
    @State private var first: [Int]?
    @State private var step: Step
    @State private var message: Text?

    /// `first`: drawn once already, for snapshots of PL03; `ready`: the second drawing matched.
    init(grid: Int = 3, first: [Int]? = nil, ready: Bool = false, done: @escaping (Pattern?) -> Void) {
        self.done = done
        _grid = State(initialValue: grid)
        _first = State(initialValue: first)
        _step = State(initialValue: first == nil ? .draw : ready ? .ready : .again)
    }

    /// Forward, the next page comes in from the trailing side; Back, from the leading one.
    @State private var forward = true
    /// The page about to slide: a drawing meanwhile is ignored, Back cancels it.
    @State private var moving: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            TitleBar {
                Button {
                    if step != .draw {
                        go(.draw, forward: false)
                    } else {
                        done(nil)
                    }
                } label: {
                    (step == .draw ? Text("Cancel", bundle: .module) : Text("Back", bundle: .module))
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
            ZStack {
                page
                    .id(step)
                    .transition(.asymmetric(
                        insertion: .move(edge: forward ? .trailing : .leading),
                        removal: .move(edge: forward ? .leading : .trailing)
                    ))
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .clipped()
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
    }

    @ViewBuilder private var page: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    heading
                        .textStyle(.displaySheet)
                        .foregroundStyle(ColorToken.textPrimary.color)
                        .multilineTextAlignment(.center)
                        .padding(.top, 20)
                    if step != .ready {
                        (message ?? subtitle)
                            .textStyle(.sheetBody)
                            .foregroundStyle(message == nil ? ColorToken.textSecondary.color : ColorToken.textDestructive.color)
                            .multilineTextAlignment(.center)
                            .padding(.top, 8)
                            .accessibilityIdentifier("patternSetup.message")
                    }
                    switch step {
                    case .draw:
                        SegmentedControl(selection: $grid, options: Pattern.grids) { grid in
                            Text("\(grid) × \(grid)", bundle: .module, comment: "N27 PL02: a grid size, e.g. '3 × 3'")
                        }
                        .padding(.horizontal, 26)
                        .padding(.top, 22)
                        .accessibilityIdentifier("patternSetup.grid")
                        PatternPad(grid: grid, drawn: drawn)
                            .id(grid)
                            .frame(maxWidth: 320)
                            .padding(.horizontal, 40)
                            .padding(.top, 26)
                        Text("Bigger grids are harder to guess.", bundle: .module, comment: "N27 PL02: under the dots")
                            .textStyle(.sheetBody)
                            .foregroundStyle(ColorToken.textSecondary.color)
                            .multilineTextAlignment(.center)
                            .padding(.top, 22)
                    case .again:
                        PatternPad(grid: grid, drawn: drawn)
                            .frame(maxWidth: 320)
                            .padding(.horizontal, 40)
                            .padding(.top, 26)
                    case .ready:
                        // The pattern itself, small, to see what was saved.
                        PatternPad(grid: grid, isEnabled: false, shown: first ?? []) { _ in .accepted }
                            .frame(maxWidth: 200)
                            .padding(.top, 22)
                            .accessibilityHidden(true)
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
            .accessibilityIdentifier("patternSetup.step.\(String(describing: step))")
            if step == .ready {
                Button {
                    if let first { done(Pattern(grid: grid, dots: first)) }
                } label: {
                    Text("Save", bundle: .module)
                }
                .buttonStyle(.primary)
                .accessibilityIdentifier("patternSetup.set")
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }
        }
    }

    private var heading: Text {
        switch step {
        case .draw: Text("Draw your pattern", bundle: .module, comment: "N27 PL02: heading over the dots")
        case .again: Text("Draw it again", bundle: .module, comment: "N27 PL03: heading over the dots, the second time")
        case .ready: Text("Your pattern is ready", bundle: .module, comment: "N27 PL03: both drawings matched; the pattern and Save below")
        }
    }

    private var subtitle: Text {
        if step == .draw {
            Text("Join at least 4 dots in one line.", bundle: .module, comment: "N27 PL02: under 'Draw your pattern'")
        } else {
            Text("To be sure you remember it.", bundle: .module, comment: "N27 PL03: under 'Draw it again'")
        }
    }

    private func drawn(_ dots: [Int]) -> PatternPad.Outcome {
        guard moving == nil else { return .accepted }
        guard let first, step == .again else {
            guard Pattern(grid: grid, dots: dots).isLongEnough else {
                message = Text("Join at least 4 dots.", bundle: .module, comment: "N27 PL02: the drawn line was too short")
                return .rejected
            }
            first = dots
            go(.again)
            return .accepted
        }
        guard dots == first else {
            message = Text("Not the same. Draw it as before.", bundle: .module, comment: "N27 PL03: the second drawing didn't match the first")
            return .rejected
        }
        go(.ready)
        return .accepted
    }

    /// The line stays a moment, then the page slides.
    private func go(_ next: Step, forward: Bool = true) {
        moving?.cancel()
        moving = Task { @MainActor in
            defer { moving = nil }
            if forward { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled else { return }
            self.forward = forward
            message = nil
            if next == .draw { first = nil }
            withAnimation(.smooth(duration: 0.4)) { step = next }
        }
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
                case .gone:
                    // R11: the pattern was turned off on another device; the owner opens with Face ID or the passcode.
                    Task {
                        if await AppLock.deviceOwner(String(appLocalized: "Unlock MimoDays", bundle: .module, comment: "Why Face ID is asked for: to open the locked app"), orNoPasscode: true) {
                            opened()
                        }
                    }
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
