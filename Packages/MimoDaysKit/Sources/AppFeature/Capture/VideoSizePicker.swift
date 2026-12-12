import Core
import DesignSystem
import SwiftUI

/// N23: normal video at 30 or 60 frames a second.
struct FrameRatePicker: View {
    @Binding var rate: Int
    /// P15.4: the rate the camera runs at now when the iPhone holds it below the one chosen.
    var reducedRate: Int? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SegmentedControl(selection: $rate, options: [30, 60]) { Text("\($0) fps", bundle: .module) }
                .accessibilityIdentifier("cameraSettings.frameRate")
            if let reducedRate, reducedRate < rate {
                Text("Right now this iPhone films at \(Text("\(reducedRate) fps", bundle: .module)).", bundle: .module, comment: "Under the 30 / 60 fps picker (P15.4): heat, Low Power Mode or two cameras at once hold the camera below the chosen rate, e.g. 30 fps")
                    .textStyle(.rowCaption)
                    .foregroundStyle(ColorToken.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
    }
}

/// X01/X02: the size picker and the line under it.
struct VideoSizePicker: View {
    @Binding var size: VideoSize
    /// P3.3: the width both cameras record at now when the iPhone holds them below the size.
    var reducedWidth: Int32? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SegmentedControl(selection: $size, options: VideoSize.allCases) { $0.label }
                .accessibilityIdentifier("cameraSettings.videoSize")
            caption
                .textStyle(.rowCaption)
                .foregroundStyle(ColorToken.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
    }

    /// The size a minute is fixed per size, the same on every iPhone (Andrew, 2026-12-04): `VideoSize.megabytesPerMinute`.
    private var caption: Text {
        let same = Text("Both cameras always record at the same size.", bundle: .module, comment: "Under the video size picker (P3.4)")
        let minute = Text("~\(size.megabytesPerMinute) MB a minute with both cameras.", bundle: .module, comment: "Under the video size picker: about how much a minute of video takes at this size")
        let caption = Text("\(minute) \(same)", bundle: .module, comment: "Under the video size picker: the measured size a minute, then that both cameras record at the same size")
        return reduced.map { Text("\(caption) \($0)", bundle: .module) } ?? caption
    }

    /// "Right now this iPhone can record both at 720p."
    private var reduced: Text? {
        guard let reducedWidth, reducedWidth < size.maxFormatWidth else { return nil }
        let lines = reducedWidth >= 1280 ? "720p" : "480p"
        return Text("Right now this iPhone can record both at \(lines).", bundle: .module, comment: "Under the video size picker (P3.3): the iPhone's camera budget holds both cameras below the chosen size, e.g. 720p")
    }
}
