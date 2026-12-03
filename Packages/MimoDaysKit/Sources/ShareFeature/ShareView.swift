import DesignSystem
import SwiftUI

/// P3d: the share screen. Draft until the Penpot frames are approved: what came, by day, and Save.
public struct ShareView: View {
    @Bindable var model: ShareModel
    let finish: (_ saved: Bool) -> Void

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
                .accessibilityIdentifier("share.cancel")
            } title: {
                Text("Add to MimoDays", bundle: .module).textStyle(.editorTitle).foregroundStyle(ColorToken.textPrimary.color)
            }
            .padding(.horizontal, 16)
            ScrollView {
                switch model.phase {
                case .loading:
                    ProgressView().padding(.top, 40)
                case .empty:
                    Text("Nothing here can become a moment", bundle: .module).padding(.top, 40)
                default:
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(model.previews) { preview in
                            HStack {
                                if let image = model.thumbnails[preview.id] {
                                    Image(uiImage: image).resizable().scaledToFill().frame(width: 64, height: 64).clipped()
                                }
                                if case let .text(text) = preview.kind { Text(text).lineLimit(4) }
                                Spacer()
                                Text(preview.capturedAt.instant, format: .dateTime.day().month().year())
                            }
                        }
                    }
                    .padding(16)
                }
            }
            Button {
                if model.save() { finish(true) }
            } label: {
                Text("Save", bundle: .module)
            }
            .buttonStyle(.primary)
            .disabled(model.phase != .ready)
            .accessibilityIdentifier("share.save")
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
        .task { await model.load() }
    }
}
