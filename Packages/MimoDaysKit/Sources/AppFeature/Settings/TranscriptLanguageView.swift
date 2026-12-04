import Core
import DesignSystem
import SwiftUI

/// Settings › Appearance › Voice-note language (Andrew, 2026-12-04): the language voice notes are written down in,
/// MimoDays' own by default. Only the languages iOS can transcribe on this iPhone are offered; the Language page's
/// layout.
struct TranscriptLanguageView: View {
    @Bindable var language = TranscriptLanguage.shared
    var transcriber: any VoiceTranscriber = OnDeviceTranscriber()
    @State private var available: [String] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            BackTitleBar(back: Text("Appearance", bundle: .module), title: Text("Voice-note language", bundle: .module, comment: "Settings › Appearance: the language voice notes are transcribed in")) { dismiss() }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    DataCard {
                        choice(
                            Text("Same as MimoDays", bundle: .module, comment: "Voice-note language: follow the app's language"),
                            detail: Text(verbatim: AppLanguage.nativeName(AppLanguage.shared.locale.identifier)),
                            code: nil
                        )
                    }
                    .padding(.horizontal, 16)
                    if !available.isEmpty {
                        DataCard {
                            ForEach(available, id: \.self) { code in
                                if code != available.first { DataSeparator() }
                                choice(Text(verbatim: AppLanguage.nativeName(code)), detail: nil, code: code)
                                    .environment(\.layoutDirection, Locale(identifier: code).language.characterDirection == .rightToLeft ? .rightToLeft : .leftToRight)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 20)
                    }
                    DataNote(text: Text("Voice notes are written down on this iPhone. Only the languages iOS can do that for are listed.", bundle: .module, comment: "Voice-note language: under the list"))
                        .padding(.horizontal, 22)
                        .padding(.top, 12)
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
        .task {
            var found: [String] = []
            for code in AppLanguage.supported where await OnDeviceTranscriber.canTranscribe(code) { found.append(code) }
            available = found
        }
    }

    private func choice(_ title: Text, detail: Text?, code: String?) -> some View {
        let isSelected = language.code == code
        return Button {
            language.code = code
            // The language's model, if iOS hasn't got it yet, comes down now rather than at the next voice note.
            Task { [transcriber] in await transcriber.prepare() }
        } label: {
            HStack(spacing: 8) {
                title.textStyle(.rowTitle)
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let detail {
                    detail.textStyle(.rowDetail).foregroundStyle(ColorToken.textTertiary.color)
                }
                if isSelected {
                    Icon.glyphCheck.image
                        .resizable()
                        .frame(width: 22, height: 22)
                        .foregroundStyle(ColorToken.textLink.color)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: Size.rowHeight)
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("transcriptLanguage.\(code ?? "app")")
    }
}
