import AVFoundation
import QuartzCore

/// A camera's picture on screen. Each capture session keeps its own preview layers for good, and this shows the one
/// of the session running: a preview layer moved from one session to another is attached again by the session it
/// left when that one's change goes live, which AVFoundation stops the app for (Andrew's device, 2026-12-07,
/// switching to Slow-mo and back).
public final class CameraPreviewContainer: CALayer {
    /// The preview shown now; changed on the main thread only.
    public private(set) var preview: AVCaptureVideoPreviewLayer

    init(_ preview: AVCaptureVideoPreviewLayer) {
        self.preview = preview
        super.init()
        addSublayer(preview)
    }

    /// Core Animation's copy for drawing; never one that's shown.
    override init(layer: Any) {
        // swiftlint:disable:next force_cast
        preview = (layer as! CameraPreviewContainer).preview
        super.init(layer: layer)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    @MainActor
    func show(_ next: AVCaptureVideoPreviewLayer) {
        guard next !== preview else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The slow preview may have gone to the other camera's container meanwhile: only one still here is taken out.
        if preview.superlayer === self { preview.removeFromSuperlayer() }
        next.frame = bounds
        addSublayer(next)
        preview = next
        CATransaction.commit()
    }

    override public func layoutSublayers() {
        super.layoutSublayers()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sublayers?.forEach { $0.frame = bounds }
        CATransaction.commit()
    }
}
