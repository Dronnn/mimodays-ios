import Core
import DesignSystem
import SwiftUI

/// P3d: "Add to MimoDays", built like Import (E05): what came as hand-cut tiles or a paper card, where it goes, the
/// place switch, and Save. Saved moments come into MimoDays the next time it opens.
public struct ShareView: View {
    @Bindable var model: ShareModel
    let finish: (_ saved: Bool) -> Void
    @State private var failed = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 4)
    private static let tileShapes: [AnyShape] = [AnyShape(StripBlobA()), AnyShape(StripBlobB()), AnyShape(StripBlobC()), AnyShape(StripBlobD())]

    public init(model: ShareModel, finish: @escaping (_ saved: Bool) -> Void) {
        self.model = model
        self.finish = finish
    }

    public var body: some View {
        VStack(spacing: 0) {
            TitleBar {
                Button {
                    model.discard()
                    finish(false)
                } label: {
                    Text("Cancel", bundle: .module).textStyle(.editorCancel).foregroundStyle(ColorToken.textPrimary.color)
                }
                .buttonStyle(.plain)
                .disabled(model.phase == .saving)
                .accessibilityIdentifier("share.cancel")
            } title: {
                Text("Add to MimoDays", bundle: .module)
                    .textStyle(.editorTitle)
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
            }
            .frame(minHeight: Size.minimumTapTarget)
            .padding(.horizontal, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch model.phase {
                    case .loading:
                        ProgressView().tint(ColorToken.actionCoral.color).frame(maxWidth: .infinity).padding(.top, 48)
                    case .empty:
                        empty
                    default:
                        if !media.isEmpty { tiles }
                        if let text { paper(text).padding(.top, media.isEmpty ? 0 : 12) }
                        summary
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
            }
            if model.phase != .empty {
                Button {
                    if model.save() { finish(true) } else { failed = true }
                } label: {
                    Text("Save", bundle: .module)
                }
                .buttonStyle(.primary)
                .disabled(model.phase != .ready)
                .accessibilityIdentifier("share.save")
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
        .task { if model.phase == .loading { await model.load() } }
        .alert(Text("Couldn't save", bundle: .module), isPresented: $failed) {
            Button(role: .cancel) { finish(false) } label: { Text("OK", bundle: .module) }
        } message: {
            Text("Nothing was added. Try sharing it again.", bundle: .module)
        }
    }

    private var media: [ShareModel.Preview] {
        model.previews.filter { if case .text = $0.kind { false } else { true } }
    }

    private var text: (preview: ShareModel.Preview, words: String)? {
        for preview in model.previews { if case let .text(words) = preview.kind { return (preview, words) } }
        return nil
    }

    /// Up to eight, like Import; the eighth says how many more there are.
    private var tiles: some View {
        LazyVGrid(columns: columns, spacing: 4) {
            ForEach(media.prefix(8)) { preview in
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        if let image = model.thumbnails[preview.id] {
                            Image(uiImage: image).resizable().scaledToFill()
                        } else {
                            ColorToken.surfaceChip.color
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if case let .video(duration) = preview.kind { VideoBadge(duration: duration).padding(6) }
                    }
                    .overlay(alignment: .topLeading) {
                        if case .photo(isLivePhoto: true) = preview.kind {
                            LiveBadge(label: Text("Live Photo", bundle: .module)).scaleEffect(0.85, anchor: .topLeading).padding(5)
                        }
                    }
                    .overlay {
                        if preview.id == media.prefix(8).last?.id, media.count > 8 {
                            ZStack {
                                ColorToken.mediaScrim.color
                                Text(verbatim: "+\(media.count - 7)").textStyle(.sheetTitle).foregroundStyle(.white)
                            }
                        }
                    }
                    .clipShape(Self.tileShapes[preview.id % Self.tileShapes.count])
                    .accessibilityHidden(true)
            }
        }
    }

    /// The words as a written moment's paper: what MimoDays will keep (its first 500 characters).
    private func paper(_ text: (preview: ShareModel.Preview, words: String)) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Today, \(text.preview.capturedAt.instant.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: TimeZone(identifier: text.preview.capturedAt.timeZoneID) ?? .current)))", bundle: .module)
                .textStyle(.meta)
                .foregroundStyle(ColorToken.textSecondary.color)
            Text(String(text.words.prefix(ShareModel.textLimit)))
                .textStyle(.paperTile)
                .foregroundStyle(ColorToken.textPrimary.color)
                .lineLimit(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Spacer()
                Icon.glyphText.image
                    .resizable()
                    .frame(width: 18, height: 18)
                    .foregroundStyle(ColorToken.actionCoral.color)
                    .accessibilityHidden(true)
            }
        }
        .padding(18)
        .background(ColorToken.surfaceCard.color, in: HandCutCard())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("share.text")
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 0) {
            title
                .textStyle(.sheetTitle)
                .foregroundStyle(ColorToken.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 2)
                .padding(.top, 16)
            Group {
                if media.isEmpty {
                    Text("It goes to today. You'll find it in MimoDays the next time you open it.", bundle: .module)
                } else {
                    Text("Each one goes to the day it was taken. You'll find them in MimoDays the next time you open it.", bundle: .module)
                }
            }
            .textStyle(TextStyle(.body, size: 14.5, weight: 500, lineHeight: 1.2, relativeTo: .subheadline))
            .foregroundStyle(ColorToken.textBody.color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 2)
            .padding(.top, 7)
            if model.hasPlaces {
                DataCard {
                    DataToggleRow(title: Text("Keep the place", bundle: .module), detail: Text("city level", bundle: .module), isOn: $model.keepsPlace)
                        .accessibilityIdentifier("share.place")
                }
                .padding(.top, 20)
            }
            if model.livePhotosAsStills > 0 {
                Text("Live Photos come in from here as photos. To keep the motion, use Import from Photos in MimoDays.", bundle: .module, comment: "Share screen: Photos' Share hands over a Live Photo's still only")
                    .textStyle(.meta)
                    .foregroundStyle(ColorToken.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
                    .padding(.top, 14)
                    .accessibilityIdentifier("share.liveAsStill")
            }
            if model.leftOut > 0 {
                Text("\(model.leftOut) couldn't be added", bundle: .module)
                    .textStyle(.meta)
                    .foregroundStyle(ColorToken.textSecondary.color)
                    .padding(.horizontal, 2)
                    .padding(.top, 14)
            }
        }
    }

    /// "3 photos and videos", "1 video", "Written moment"; with words too, "2 photos · Written moment".
    private var title: Text {
        let videos = media.count { if case .video = $0.kind { true } else { false } }
        let photos = media.count - videos
        let files: Text? = switch (photos, videos) {
        case (0, 0): nil
        case let (photos, 0): Text("\(photos) photos", bundle: .module)
        case let (0, videos): Text("\(videos) videos", bundle: .module)
        default: Text("\(media.count) photos and videos", bundle: .module)
        }
        let written = Text("Written moment", bundle: .module)
        switch (files, text != nil) {
        case let (files?, true): return Text("\(files) · \(written)")
        case let (files?, false): return files
        default: return written
        }
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Text("Nothing here can become a moment", bundle: .module)
                .textStyle(.sheetTitle)
                .foregroundStyle(ColorToken.textPrimary.color)
            Text("MimoDays takes photos, videos, Live Photos and text.", bundle: .module)
                .textStyle(.meta)
                .foregroundStyle(ColorToken.textSecondary.color)
            Button {
                finish(false)
            } label: {
                Text("OK", bundle: .module)
            }
            .buttonStyle(.primary)
            .padding(.top, 20)
            .accessibilityIdentifier("share.close")
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 48)
    }
}
