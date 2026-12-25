import AppKit
import SwiftUI
import EditorCore

/// The Export popover (EXP-001, CAP-006): format, subtitles, then a save panel. While an
/// export runs it shows progress and Cancel instead.
///
/// Captions are drawn into the video. Not in the export yet: titles, images and other layers
/// (they're drawn over the preview, not by the compositor); the panel says so when the video
/// has any.
struct ExportPanel: View {
    let session: EditorSession
    @Environment(\.dismiss) private var dismiss
    @AppStorage("ExportCodec", store: .app) private var codec = ExportCodec.h264.rawValue
    @AppStorage("ExportSubtitles", store: .app) private var subtitles = true
    /// The languages ticked last time, as codes ("cs,es"). None to start with.
    @AppStorage("ExportSubtitleLanguages", store: .app) private var languageCodes = ""
    /// Read so the offered languages follow Settings ▸ Languages you speak.
    @AppStorage(SpokenLanguages.key, store: .app) private var spokenCodes = ""
    @AppStorage("YouTubeLoudness", store: .app) private var youTubeReady = true
    @AppStorage("LoudnessTarget", store: .app) private var target = -14.0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export").font(.headline)
            if let progress = session.exportJob.progress {
                ProgressView(value: progress) {
                    Text(session.exportJob.translatingSubtitles ? "Translating the subtitles…"
                         : "Exporting… \(Int(progress * 100))%").font(.system(size: 12))
                }
                HStack {
                    Spacer()
                    Button("Cancel Export") { session.cancelExport() }
                }
            } else {
                Text("1080p · \(frameRate) · from the original files")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Picker("Format", selection: $codec) {
                    ForEach(ExportCodec.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                }
                Toggle("Subtitles files (.srt)", isOn: $subtitles)
                if subtitles { subtitleLanguages.padding(.leading, 20) }
                Toggle("Make YouTube-ready (\(LoudnessMeter.format(target)))", isOn: $youTubeReady)
                    .help("Brings the whole video to YouTube's loudness and keeps peaks under −1.5 dB")
                if let blocker = session.exportBlocker {
                    Text(blocker).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }
                    Button("Export…") { chooseFileAndExport() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(session.exportBlocker != nil)
                }
            }
        }
        .padding(16)
        .frame(width: 320)
    }

    private var frameRate: String {
        let fps = session.project.sources.first { $0.kind != .image && !$0.isBlank }?.fps ?? 30
        return fps.rounded() == fps ? "\(Int(fps)) fps" : String(format: "%.2f fps", fps)
    }

    /// The spoken language (the .srt), then the languages to translate into (.cs.srt …).
    private var subtitleLanguages: some View {
        let spoken = Subtitles.spokenLanguages(project: session.project, video: session.video, resolved: session.resolved)
        return VStack(alignment: .leading, spacing: 6) {
            Text("In \(spoken.isEmpty ? "the spoken language" : spoken.map(\.name).joined(separator: " and ")), as spoken")
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
            Text("Also translated into:").font(.system(size: 12))
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                      alignment: .leading, spacing: 4) {
                ForEach(offered(spoken: spoken)) { language in
                    Toggle(language.name, isOn: ticked(language))
                        .toggleStyle(.checkbox).font(.system(size: 12))
                }
            }
            // Any other language: ticked, it joins the list above.
            Menu("Other language…") {
                ForEach(Language.all.filter { l in !offered(spoken: spoken).contains { $0.code == l.rawValue } }, id: \.self) { l in
                    Button(l.name) { ticked(SubtitleLanguage(l)).wrappedValue = true }
                }
            }
            .menuStyle(.borderlessButton).fixedSize().font(.system(size: 12))
            Text(APIKeyStore.key == nil && !chosen(spoken: spoken).isEmpty
                 ? "Translating needs your \(AIProvider.chosen.name) API key (Settings ▸ API Keys)."
                 : "Translated by the AI while the video exports, and kept: exporting again only translates what changed.")
                .font(.system(size: 11))
                .foregroundStyle(APIKeyStore.key == nil && !chosen(spoken: spoken).isEmpty ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The languages to offer: the user's own, the most spoken ones and any other ticked
    /// before, except the one the whole video is spoken in.
    static func offered(spoken: [Language], mine: [Language] = SpokenLanguages.current, ticked: String = "") -> [SubtitleLanguage] {
        let extra = ticked.split(separator: ",").compactMap { SubtitleLanguage.choice(String($0)) }
        return Language.unique(SubtitleLanguage.choices(spoken: mine).map(\.spoken) + extra.map(\.spoken))
            .map(SubtitleLanguage.init)
            .filter { spoken.count != 1 || $0.spoken != spoken[0] }
    }

    private func offered(spoken: [Language]) -> [SubtitleLanguage] {
        Self.offered(spoken: spoken, mine: SpokenLanguages.parse(spokenCodes) ?? SpokenLanguages.fromMac, ticked: languageCodes)
    }

    /// The ticked languages that are on offer for this video.
    private func chosen(spoken: [Language]) -> [SubtitleLanguage] {
        let codes = Set(languageCodes.split(separator: ",").map(String.init))
        return offered(spoken: spoken).filter { codes.contains($0.code) }
    }

    private func ticked(_ language: SubtitleLanguage) -> Binding<Bool> {
        Binding(get: {
            languageCodes.split(separator: ",").contains(Substring(language.code))
        }, set: { on in
            var codes = languageCodes.split(separator: ",").map(String.init).filter { $0 != language.code }
            if on { codes.append(language.code) }
            languageCodes = codes.joined(separator: ",")
        })
    }

    private func chooseFileAndExport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.quickTimeMovie, .mpeg4Movie]
        // A Short gets its own name: "My talk - Short 1.mp4".
        panel.nameFieldStringValue = session.suggestedExportName + ".mp4"
        panel.directoryURL = URL.moviesDirectory
        panel.message = "Choose where to save the video."
        dismiss()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let spoken = Subtitles.spokenLanguages(project: session.project, video: session.video, resolved: session.resolved)
        session.export(to: url, codec: ExportCodec(rawValue: codec) ?? .h264, subtitles: subtitles,
                       languages: chosen(spoken: spoken))
    }
}
