@preconcurrency import AVFoundation
import Core
import DesignSystem
import Persistence
import SwiftUI

/// N13 (§X8 TR02/TR03): a video moment's ends, both cameras together or each on its own, over a preview that plays
/// the part kept. Keep the whole video on: the ends are only remembered. Off: Done cuts the files, after one ask.
struct MomentTrimView: View {
    struct Video {
        let mainURL: URL
        let selfieURL: URL?
        /// As filmed: no edits.
        let timing: VideoTiming
        /// The main stream's upright size; zero: read from the file.
        let pixelSize: CGSize
    }

    let model: TrimModel
    let video: Video
    /// `cut`: Keep the whole video was off.
    let onDone: (_ model: TrimModel, _ cut: Bool) -> Void

    @State private var player = AVPlayer()
    @State private var time = 0.0
    @State private var frames: [UIImage] = []
    @State private var selfieFrames: [UIImage] = []
    @State private var asksToCut = false
    @State private var observer: Any?
    @State private var endObserver: (any NSObjectProtocol)?
    @State private var uprightSize: CGSize?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            bar
            preview
                .padding(.horizontal, 64)
                .padding(.top, 12)
                .frame(minHeight: 120, maxHeight: .infinity)
            // Large text on a short screen: the picture gives way first, then the controls scroll.
            ViewThatFits(in: .vertical) {
                controls
                ScrollView { controls }.scrollBounceBehavior(.basedOnSize)
            }
            .layoutPriority(1)
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
        .task { await load() }
        // Off the selfie's own ends, the preview hides it outside them, as the card will.
        .task(id: model.camera == .selfie ? nil : model.edits(MomentEdits()).selfieTrim) { await compose() }
        .onDisappear(perform: stop)
        .confirmationDialog(Text("Delete the cut seconds?", bundle: .module), isPresented: $asksToCut, titleVisibility: .visible) {
            Button(role: .destructive) { finish(cut: true) } label: { Text("Cut the video", bundle: .module) }
        } message: {
            Text("They can't be brought back. To trim again later, keep the whole video.", bundle: .module)
        }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            Text(label)
                .textStyle(.rowTitle)
                .monospacedDigit()
                .foregroundStyle(ColorToken.textPrimary.color)
                .padding(.top, 14)
                .accessibilityIdentifier("momentTrim.range")
            TrimRange(
                start: Binding(get: { model.span.start }, set: { model.setStart($0); seek(model.span.start) }),
                end: Binding(get: { model.span.end }, set: { model.setEnd($0); seek(max(model.span.end - 1, model.span.start)) }),
                length: model.duration, shortest: TrimModel.shortest,
                frames: model.camera == .selfie && !selfieFrames.isEmpty ? selfieFrames : frames, playhead: time
            )
            .frame(height: 56)
            .padding(.horizontal, 24)
            .padding(.top, 12)
            if model.hasSelfie {
                SegmentedControl(selection: Binding(get: { model.camera }, set: { model.camera = $0 }), options: TrimModel.Camera.allCases) { camera in
                    switch camera {
                    case .both: Text("Both cameras", bundle: .module, comment: "Trim (TR02): one cut for both cameras")
                    case .main: Text("Main", bundle: .module, comment: "Trim (TR03): the main camera's own ends")
                    case .selfie: Text("Selfie", bundle: .module, comment: "Trim (TR03): the selfie camera's own ends")
                    }
                }
                .accessibilityIdentifier("momentTrim.camera")
                .padding(.horizontal, 24)
                .padding(.top, 20)
            }
            DataToggleRow(
                title: Text("Keep the whole video", bundle: .module, comment: "Trim (TR02): the switch that only remembers the ends"),
                detail: Text("Trim again any time. Off: the cut seconds are deleted.", bundle: .module, comment: "Trim (TR02): under Keep the whole video"),
                isOn: Binding(get: { model.keepsWhole }, set: { model.keepsWhole = $0 })
            )
            .background(ColorToken.surfaceCard.color, in: HandCutCard(cornerRadius: 16, wobble: 1.5))
            .accessibilityIdentifier("momentTrim.keepWhole")
            .padding(.horizontal, 24)
            .padding(.top, 16)
            .padding(.bottom, 12)
        }
    }

    /// `Navigation / Editor bar`: Cancel, Trim, Done.
    private var bar: some View {
        TitleBar {
            Button { dismiss() } label: {
                Text("Cancel", bundle: .module)
                    .textStyle(.editorCancel)
                    .foregroundStyle(ColorToken.textLink.color)
                    .padding(.horizontal, 16)
                    .frame(minHeight: Size.minimumTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("momentTrim.cancel")
        } title: {
            Text("Trim", bundle: .module)
                .textStyle(.editorTitle)
                .foregroundStyle(ColorToken.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
        } trailing: {
            Button {
                if model.keepsWhole || model.isWhole { finish(cut: false) } else { asksToCut = true }
            } label: {
                Text("Done", bundle: .module)
                    .textStyle(.editorDone)
                    .foregroundStyle(ColorToken.textLink.color)
                    .padding(.horizontal, 16)
                    .frame(minHeight: Size.minimumTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("momentTrim.done")
        }
        .padding(.top, 8)
    }

    private var preview: some View {
        let size = uprightSize ?? video.pixelSize
        // The format's frame, as it is composed and as the card shows it.
        let ratio = video.timing.format?.aspectRatio ?? (size.height > 0 ? size.width / size.height : 9.0 / 16.0)
        return PlayerLayerView(player: player)
            .aspectRatio(ratio, contentMode: .fit)
            .clipShape(MemoryCardOutline())
            .overlay { MemoryCardOutline().strokeBorder(ColorToken.surfaceCard.color, lineWidth: 5) }
            .overlay(alignment: .bottom) {
                if model.camera == .selfie {
                    Text(
                        "The selfie window shows from \(TrimModel.clock(model.selfie.start)) to \(TrimModel.clock(model.selfie.end)); the main camera plays on",
                        bundle: .module, comment: "Trim (TR03): over the preview while the selfie's own ends are set"
                    )
                    .textStyle(TextStyle(.label, size: 13, weight: 700, lineHeight: 1.2, relativeTo: .footnote))
                    .foregroundStyle(ColorToken.textOnCoral.color)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(ColorToken.mediaScrim.color, in: HandCutCard(cornerRadius: 12, wobble: 1.5))
                    .padding(14)
                }
            }
            .accessibilityHidden(true)
    }

    private var label: String {
        let span = model.span
        let range = "\(TrimModel.clock(span.start)) – \(TrimModel.clock(span.end))"
        if model.camera == .selfie {
            return String(appLocalized: LocalizedStringResource(
                "Selfie \(range) · \(TrimModel.seconds(span.duration)) s", bundle: .atURL(Bundle.module.bundleURL),
                comment: "Trim (TR03): the selfie's kept part and its length"
            ))
        }
        return String(appLocalized: LocalizedStringResource(
            "\(range) · \(TrimModel.seconds(span.duration)) s of \(TrimModel.seconds(model.duration)) s", bundle: .atURL(Bundle.module.bundleURL),
            comment: "Trim (TR02): the kept part, its length and the whole video's"
        ))
    }

    private func finish(cut: Bool) {
        stop()
        onDone(model, cut)
        dismiss()
    }

    private func seek(_ seconds: Double) {
        time = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// The whole video in its look, with its pieces and the selfie's own ends once they're set apart; the place kept.
    private func compose() async {
        var timing = video.timing
        if model.camera != .selfie, let selfieTrim = model.edits(MomentEdits()).selfieTrim { timing.edits = MomentEdits(selfieTrim: selfieTrim, look: timing.edits?.look) }
        guard let composed = try? await VideoComposer.compose(mainURL: video.mainURL, selfieURL: video.selfieURL, timing: timing),
              !Task.isCancelled else { return }
        let at = player.currentItem == nil ? model.span.start : time
        player.replaceCurrentItem(with: composed.playerItem())
        seek(at)
        player.play()
    }

    private func load() async {
        if video.pixelSize == .zero, let track = try? await AVURLAsset(url: video.mainURL).loadTracks(withMediaType: .video).first,
           let (natural, transform) = try? await track.load(.naturalSize, .preferredTransform) {
            let turned = natural.applying(transform)
            uprightSize = CGSize(width: abs(turned.width), height: abs(turned.height))
        }
        guard !Task.isCancelled else { return }
        player.isMuted = true
        // Round and round the part kept; the file's own end too, where the player stops by itself.
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { now in
            MainActor.assumeIsolated {
                time = now.seconds
                let span = model.span
                if now.seconds >= span.end - 0.04 || now.seconds < span.start - 0.1 { loop() }
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                if (note.object as? AVPlayerItem) === player.currentItem { loop() }
            }
        }
        let look = video.timing.edits?.look
        frames = await Self.frames(of: video.mainURL, length: model.duration, offset: 0, look: look)
        if let selfie = video.selfieURL {
            selfieFrames = await Self.frames(of: selfie, length: model.duration, offset: video.timing.selfieOffset, look: look)
        }
    }

    private func loop() {
        seek(model.span.start)
        player.play()
    }

    private func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
    }

    /// Eight frames across the main video's seconds; a selfie's at the same moments of its own file.
    nonisolated private static func frames(of url: URL, length: Double, offset: Double, look: VideoLook?) async -> [UIImage] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 160)
        var images: [UIImage] = []
        for index in 0..<8 {
            let seconds = max(length * (Double(index) + 0.5) / 8 - offset, 0)
            if let image = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image { images.append(UIImage(cgImage: LookFilter.image(image, look: look))) }
        }
        return images
    }
}
