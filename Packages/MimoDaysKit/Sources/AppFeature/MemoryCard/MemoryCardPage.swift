import Core
import DesignSystem
import Persistence
import SwiftUI

/// One moment in the pager (U20-U35): the two-sided card in the moment's shape, Swap cameras and Flip under it,
/// then the voice note. The card, its buttons and the voice note's place are centred together, so every shape sits
/// in the same area. A video plays while its page is the one on screen, round and round through flips, and stops
/// when swiped away; on the back it plays on silently.
struct MemoryCardPage: View {
    let model: MomentViewerModel
    let moment: ViewerMoment
    let isCurrent: Bool
    /// The screen's width: the window's layout counts from it.
    let screenWidth: CGFloat
    /// Opens Edit moment (the back's "+" links).
    let edit: () -> Void
    /// Moves to the next (+1) or previous (-1) moment (VoiceOver).
    let step: (Int) -> Void
    @State private var playback: ViewerVideoPlayer?
    /// N13: Trim is open.
    @State private var trimming: TrimSession?
    /// Viewing only (Andrew, 2026-11-15): every card opens as recorded.
    @State private var swapped = false
    @State private var controlsShown = true
    @State private var flip: MemoryCardFlip
    /// The side a corner drag started from, while it lasts.
    @State private var dragRest: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction

    /// `angle` starts it turned: snapshots of the back and of a flip half done.
    init(
        model: MomentViewerModel, moment: ViewerMoment, isCurrent: Bool, screenWidth: CGFloat,
        angle: Double = 0, edit: @escaping () -> Void, step: @escaping (Int) -> Void
    ) {
        self.model = model
        self.moment = moment
        self.isCurrent = isCurrent
        self.screenWidth = screenWidth
        self.edit = edit
        self.step = step
        _flip = State(initialValue: MemoryCardFlip(angle: angle))
    }

    private var savedLayout: PiPLayout? { moment.video?.layout ?? moment.photo?.layout }

    private var hasWindow: Bool { moment.selfiePath != nil && savedLayout != nil }

    /// The saved window, at the corner and size of the camera's layout nearest it; a move is saved on the moment.
    private var window: MemoryCardFront.Window? {
        guard hasWindow, screenWidth > 0, let saved = savedLayout else { return nil }
        let layout = MemoryCardGeometry.windowLayout(format: moment.format, screenWidth: screenWidth)
        return MemoryCardFront.Window(
            layout: layout, placement: layout.placement(nearest: saved), rotation: saved.rotation, id: "viewer.selfieWindow",
            move: { [model, id = moment.id] placement in
                var moved = PiPLayout(layout.windowFrame(placement), source: saved.source)
                moved.arrangement = saved.arrangement
                model.setWindow(moved, for: id)
            },
            swap: { swap() },
            halves: saved.isHalves && moment.format != .square
        )
    }

    /// The folded corner is bottom trailing.
    private var cornerOnRight: Bool { direction == .leftToRight }

    var body: some View {
        GeometryReader { proxy in
            let slot = MemoryCardGeometry.slot(page: proxy.size)
            let card = MemoryCardGeometry.card(aspectRatio: moment.format.aspectRatio, in: slot)
            let side = (slot.width - card.width) / 2
            VStack(alignment: .leading, spacing: 0) {
                twoSided(card)
                    .padding(.horizontal, side)
                // A voice note alone plays from its own front (P2.3 §X1 VN04).
                if let voice = moment.voice, !flip.showsBack, moment.paperFace != .voice {
                    // A little wider than the card: 370 pt under a 359 pt one (U20).
                    VoicePill(model: model, id: moment.id, voice: voice, onPhoto: false)
                        .padding(.horizontal, -5.5)
                        .padding(.top, MemoryCardGeometry.pillGap)
                }
            }
            .padding(.top, MemoryCardGeometry.topGap + max(0, (slot.height - card.height) / 2))
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: flip.showsBack)
        .onChange(of: flip.showsBack) { _, back in playback?.isOnBack = back }
        .onChange(of: model.playingVoice == moment.id) { _, playing in playback?.isDucked = playing }
        // A trim plays the new seconds: the player starts again.
        .task(id: PlaybackKey(isCurrent: isCurrent, edits: moment.video?.timing.edits, path: moment.video?.mainPath)) {
            guard isCurrent else {
                playback?.stop()
                playback = nil
                return
            }
            // A new trim: the old player goes.
            playback?.stop()
            playback = nil
            // A swipe on while the streams load cancels this: the card left behind stays silent.
            guard moment.mediaType == .video, let items = await model.playerItems(moment.id), !Task.isCancelled else { return }
            let player = ViewerVideoPlayer(duration: moment.video?.timing.timeline.duration ?? 0)
            player.timeline = moment.video?.timing.timeline
            player.isOnBack = flip.showsBack
            playback = player
            await player.load(main: items.main, selfie: items.selfie)
            guard !Task.isCancelled else {
                player.stop()
                if playback === player { playback = nil }
                return
            }
            player.play()
        }
        .onDisappear {
            playback?.stop()
            playback = nil
        }
        .fullScreenCover(item: $trimming) { session in
            MomentTrimView(model: session.model, video: session.video) { trim, cut in
                Task { await model.trim(session.id, with: trim, cut: cut) }
            }
        }
    }

    // MARK: The card

    /// Front and back on one card that turns about its vertical axis, with a shade on the half turning away.
    /// Reduce Motion: the sides cross-fade.
    private func twoSided(_ card: CGSize) -> some View {
        let showsBack = flip.showsBack
        return ZStack {
            Group {
                if moment.mediaType == .text {
                    PaperCardFront(moment: moment, size: card, cornerOnRight: cornerOnRight, actions: cardActions, model: model)
                } else {
                    MemoryCardFront(
                        pictures: MemoryCardFront.Pictures(
                            main: model.image(moment.mainPath), selfie: model.image(moment.selfiePath),
                            isVideo: moment.mediaType == .video, duration: moment.video?.timing.timeline.duration ?? 0
                        ),
                        playback: playback, size: card, window: window,
                        // N13: outside the selfie's own seconds the main camera fills the card.
                        swapped: swapped && playback?.selfieShown != false, cornerOnRight: cornerOnRight, controlsShown: $controlsShown,
                        actions: cardActions, pieces: moment.video?.timing.pieces ?? moment.photo?.pieces ?? []
                    )
                    .overlay {
                        // EE06: a Live Photo's still first, its motion on request.
                        if let path = moment.motionPath {
                            LivePhotoPlayback(
                                url: model.url(path).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil },
                                isCurrent: isCurrent && !showsBack,
                                look: moment.look, pieces: moment.photo?.pieces ?? []
                            )
                        }
                    }
                }
            }
            .modifier(CardFace(angle: reduceMotion ? (showsBack ? 180 : 0) : flip.angle, isBack: false))
            .allowsHitTesting(!showsBack)
            .accessibilityHidden(showsBack)
            MemoryCardBack(
                model: model, moment: moment, playback: playback, size: card, cornerOnRight: cornerOnRight, edit: edit, actions: cardActions,
                trim: model.trimSession(moment.id) == nil ? nil : { trimming = model.trimSession(moment.id) }
            )
                .modifier(CardFace(angle: reduceMotion ? (showsBack ? 180 : 0) : flip.angle, isBack: true))
                .allowsHitTesting(showsBack)
                .accessibilityHidden(!showsBack)
                // Drawn turned half round, so the turned card shows it the right way.
                .rotation3DEffect(reduceMotion ? .zero : .degrees(180), axis: (x: 0, y: 1, z: 0))
        }
        // Under the side showing, its own colour: no cream rim round the back in the dark (U34). The shadow is
        // the dark plum in both appearances, not a light glow. Turned over, the card shows the back's outline the
        // right way round while this one turns with the card: mirrored ahead, it lies exactly under the back, and
        // nothing of it shows past the back's border.
        .background {
            MemoryCardOutline()
                .scale(x: showsBack && !reduceMotion ? -1 : 1)
                .fill((showsBack || moment.mediaType == .text ? ColorToken.surfaceCard : .mediaFrame).color)
                .shadow(color: Color(hex: 0x2A1B21).opacity(0.16), radius: 9, y: 6)
        }
        .modifier(CardTurn(angle: reduceMotion ? 0 : flip.angle, cornerOnRight: cornerOnRight))
        .overlay(alignment: .bottomTrailing) {
            // The fold's place, which stays put while the card turns under the finger.
            Color.clear
                .frame(width: Size.minimumTapTarget + 6, height: Size.minimumTapTarget + 6)
                .contentShape(Rectangle())
                .highPriorityGesture(flipDrag(width: card.width))
                .onTapGesture { flipOver() }
                // A hidden tap area still reaches the accessibility tree as an empty node: it says what it does.
                .accessibilityElement()
                .accessibilityLabel(Text("Flip card", bundle: .module))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { flipOver() }
                .accessibilityIdentifier("card.fold")
        }
    }

    private var cardActions: MemoryCardActions {
        MemoryCardActions(
            flip: { flipOver() },
            swap: hasWindow && !flip.showsBack ? { swap() } : nil,
            step: step,
            canStep: { [model, id = moment.id] offset in
                model.ids.firstIndex(of: id).map { model.ids.indices.contains($0 + offset) } ?? false
            }
        )
    }

    // MARK: Flip

    private func flipDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                let rest = dragRest ?? flip.rest
                dragRest = rest
                if reduceMotion { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    flip.angle = MemoryCardFlip.angle(from: rest, translation: value.translation.width, width: width, cornerOnRight: cornerOnRight)
                }
            }
            .onEnded { value in
                let rest = dragRest ?? flip.rest
                dragRest = nil
                let current = MemoryCardFlip.angle(from: rest, translation: value.translation.width, width: width, cornerOnRight: cornerOnRight)
                let predicted = MemoryCardFlip.angle(from: rest, translation: value.predictedEndTranslation.width, width: width, cornerOnRight: cornerOnRight)
                settle(at: MemoryCardFlip.settle(from: rest, angle: current, predicted: predicted))
            }
    }

    private func flipOver() {
        settle(at: flip.rest + 180)
    }

    private func settle(at target: Double) {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.45)) {
            flip.angle = target
        } completion: {
            flip.angle = MemoryCardFlip.normalized(flip.angle)
        }
    }

    private func swap() {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.5)) { swapped.toggle() }
    }
}

/// What VoiceOver can do on a card (U25): flip it, swap its cameras, go to the next or previous moment.
/// What the card's player plays: on screen, and the video as it's kept.
private struct PlaybackKey: Hashable {
    let isCurrent: Bool
    let edits: MomentEdits?
    let path: String?
}

struct MemoryCardActions {
    let flip: () -> Void
    /// Nil on a one-camera moment and on the back: no Swap cameras then.
    let swap: (() -> Void)?
    let step: (Int) -> Void
    /// Next and Previous are offered only where there is a moment to go to (rev-library).
    var canStep: (Int) -> Bool = { _ in true }
}

extension View {
    /// The card's VoiceOver actions on this element.
    func memoryCardActions(_ actions: MemoryCardActions) -> some View {
        accessibilityActions {
            Button(action: actions.flip) { Text("Flip card", bundle: .module) }
            if let swap = actions.swap {
                Button(action: swap) { Text("Swap cameras", bundle: .module) }
            }
            if actions.canStep(1) {
                Button { actions.step(1) } label: { Text("Next moment", bundle: .module) }
            }
            if actions.canStep(-1) {
                Button { actions.step(-1) } label: { Text("Previous moment", bundle: .module) }
            }
        }
    }
}
