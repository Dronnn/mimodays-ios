import SwiftUI
import UIKit

/// The picked word or sticker's touch surface over the whole picture: one finger on the piece drags it, two fingers
/// anywhere drag, resize and turn it, all at once, as in Stories. SwiftUI's drag and pinch took turns (Andrew's device,
/// 2026-12-07), so this uses UIKit's recognizers, which run together.
struct PieceGestureSurface: UIViewRepresentable {
    /// Where a one-finger drag or a tap on the piece counts, in the surface's points.
    var pieceFrame: CGRect
    /// The gesture so far: how far it moved, how much it grew, how far it turned.
    let changed: (Change) -> Void
    /// All fingers up: the gesture as it ended.
    let ended: (Change) -> Void
    /// A tap; `onPiece` when it landed on the piece.
    let tapped: (_ onPiece: Bool) -> Void

    struct Change: Equatable {
        var moved: CGSize = .zero
        var zoom: CGFloat = 1
        var turn: Angle = .zero
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        // VoiceOver reaches the piece itself, with its own actions.
        view.accessibilityElementsHidden = true
        let coordinator = context.coordinator
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.pan))
        pan.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.pinch))
        let rotation = UIRotationGestureRecognizer(target: coordinator, action: #selector(Coordinator.rotate))
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tap))
        for recognizer in [pan, pinch, rotation, tap] as [UIGestureRecognizer] {
            recognizer.delegate = coordinator
            view.addGestureRecognizer(recognizer)
        }
        coordinator.panRecognizer = pan
        return view
    }

    func updateUIView(_: UIView, context: Context) {
        context.coordinator.surface = self
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var surface: PieceGestureSurface?
        weak var panRecognizer: UIPanGestureRecognizer?
        private var change = Change()
        private var active: Set<ObjectIdentifier> = []

        /// A finger added or lifted moves the middle of the touches: the drag goes on from where it was, no jump.
        private var panBase = CGSize.zero
        private var panTouches = 0

        @objc func pan(_ recognizer: UIPanGestureRecognizer) {
            if recognizer.state == .began || recognizer.numberOfTouches != panTouches {
                if recognizer.state != .began { panBase = change.moved }
                recognizer.setTranslation(.zero, in: recognizer.view)
                panTouches = recognizer.numberOfTouches
            }
            let step = recognizer.translation(in: recognizer.view)
            update(recognizer) { $0.moved = CGSize(width: self.panBase.width + step.x, height: self.panBase.height + step.y) }
        }

        @objc func pinch(_ recognizer: UIPinchGestureRecognizer) {
            update(recognizer) { $0.zoom = recognizer.scale }
        }

        @objc func rotate(_ recognizer: UIRotationGestureRecognizer) {
            update(recognizer) { $0.turn = .radians(Double(recognizer.rotation)) }
        }

        @objc func tap(_ recognizer: UITapGestureRecognizer) {
            guard let surface else { return }
            surface.tapped(surface.pieceFrame.insetBy(dx: -12, dy: -12).contains(recognizer.location(in: recognizer.view)))
        }

        /// Each recognizer keeps its last value until every finger is up; then the whole gesture ends at once.
        private func update(_ recognizer: UIGestureRecognizer, _ apply: (inout Change) -> Void) {
            switch recognizer.state {
            case .began, .changed:
                active.insert(ObjectIdentifier(recognizer))
                apply(&change)
                surface?.changed(change)
            case .ended, .cancelled, .failed:
                guard active.remove(ObjectIdentifier(recognizer)) != nil else { return }
                guard active.isEmpty else { return }
                let done = change
                change = Change()
                panBase = .zero
                panTouches = 0
                surface?.ended(done)
            default:
                break
            }
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool {
            true
        }

        /// One finger moves the piece only from on it; two fingers work anywhere on the picture.
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard recognizer === panRecognizer, let surface, recognizer.numberOfTouches < 2 else { return true }
            return surface.pieceFrame.insetBy(dx: -12, dy: -12).contains(recognizer.location(in: recognizer.view))
        }
    }
}
