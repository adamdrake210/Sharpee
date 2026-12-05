import SwiftUI
import AVFoundation
import EditorCore

/// Shows the music / sound-effect search sheet while `session.audioSearch` is set.
struct AudioSearchPrompt: ViewModifier {
    @Bindable var session: EditorSession

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { session.audioSearch != nil },
                                           set: { if !$0 { session.audioSearch = nil } })) {
            AudioSearchSheet(session: session,
                             request: session.audioSearch ?? AudioSearchRequest(time: session.playhead, kind: .music))
        }
    }
}

/// Insert Music… / Insert Sound Effect…: type what it should sound like ("upbeat", "whoosh"),
/// press ▶ to listen, and Add puts it on the timeline at the chosen spot, with its credit kept
/// for the description.
struct AudioSearchSheet: View {
    let session: EditorSession
    let request: AudioSearchRequest

    /// The last search of each kind, so reopening the sheet shows it again.
    @MainActor static var lastWords: [AudioSearch.Kind: String] = [:]
    @MainActor static var lastResults: [AudioSearch.Kind: [AudioSearch.Result]] = [:]

    @State private var kind: AudioSearch.Kind = .music
    @State private var words = ""
    @State private var results: [AudioSearch.Result] = []
    @State private var searching = false
    @State private var inserting: AudioSearch.Result.ID?
    @State private var error: String?
    /// The result being listened to.
    @State private var playing: AudioSearch.Result.ID?
    @State private var player = AVPlayer()
    @FocusState private var fieldFocused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Insert \(kind == .music ? "Music" : "Sound Effect") at \(BrollSearchSheet.clock(request.time))")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                if searching { ProgressView().controlSize(.small) }
                Picker("", selection: $kind) {
                    ForEach(AudioSearch.Kind.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            HStack(spacing: 8) {
                TextField(kind == .music ? "Search free music, e.g. upbeat, calm piano, corporate, acoustic"
                                         : "Search free sound effects, e.g. whoosh, applause, door, ding",
                          text: $words)
                    .textFieldStyle(.roundedBorder)
                    .focused($fieldFocused)
                    .onSubmit(search)
                Button("Search", action: search)
                    .disabled(words.trimmingCharacters(in: .whitespaces).isEmpty || searching)
            }
            if let error {
                Text(error).font(.system(size: 12)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(results) { result in
                        row(result)
                        Divider()
                    }
                }
            }
            .frame(minHeight: 340)
            .overlay {
                if results.isEmpty && !searching && error == nil {
                    Text((Self.lastWords[kind] ?? "").isEmpty ? "Results show here. Press ▶ to listen."
                         : "Nothing found. Try other words (English works best\(kind == .music ? ", or a mood like calm, happy, epic" : "")).")
                        .font(.system(size: 12)).foregroundStyle(Color(Theme.secondaryLabel))
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(footnote)
                    .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 720, height: 560)
        .onAppear {
            kind = request.kind
            show(kind)
            fieldFocused = true
            #if DEBUG
            // Test switch: -testAudioSearch <words> searches straight away.
            if let w = UserDefaults.app.string(forKey: "testAudioSearch"), results.isEmpty { words = w; search() }
            #endif
        }
        .onChange(of: kind) { _, new in
            stopPreview()
            show(new)
        }
        .onDisappear(perform: stopPreview)
        .disabled(inserting != nil)
    }

    private var footnote: String {
        let place = kind == .music
            ? "Music goes on a Music layer, turned down while you speak, until the end of the video."
            : "Sounds go on a Sounds layer."
        return "From \(kind.providerName) via Openverse: only files free to use in monetised videos. \(place) Credits for the description: Transcript ▸ Copy ▸ Credits."
    }

    /// One result: ▶ to listen, its title and maker, length and licence, and Add.
    private func row(_ result: AudioSearch.Result) -> some View {
        HStack(spacing: 10) {
            Button {
                togglePreview(result)
            } label: {
                Image(systemName: playing == result.id ? "stop.circle.fill" : "play.circle.fill")
                    .font(.system(size: 22))
            }
            .buttonStyle(.plain)
            .help(playing == result.id ? "Stop" : "Listen")
            VStack(alignment: .leading, spacing: 2) {
                Text(result.credit.title.isEmpty ? "Untitled" : result.credit.title)
                    .font(.system(size: 12.5)).lineLimit(1)
                Text(([result.credit.creator] + [result.genres.prefix(3).joined(separator: ", ")])
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel)).lineLimit(1)
            }
            Spacer()
            Text(result.credit.needsCredit ? result.credit.licenseName + " · credit needed" : result.credit.licenseName)
                .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
            Text(BrollSearchSheet.clock(result.duration))
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(Color(Theme.secondaryLabel))
                .frame(width: 40, alignment: .trailing)
            Button {
                insert(result)
            } label: {
                if inserting == result.id { ProgressView().controlSize(.small) } else { Text("Add") }
            }
            .frame(minWidth: 50)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .help(result.credit.line)
    }

    /// Shows the last search of that kind (or an empty list).
    private func show(_ kind: AudioSearch.Kind) {
        words = Self.lastWords[kind] ?? ""
        results = Self.lastResults[kind] ?? []
        error = nil
    }

    private func togglePreview(_ result: AudioSearch.Result) {
        if playing == result.id { stopPreview(); return }
        // Streams the file; nothing is saved until Add.
        player.replaceCurrentItem(with: AVPlayerItem(url: result.url))
        player.play()
        playing = result.id
    }

    private func stopPreview() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        playing = nil
    }

    private func search() {
        let w = words.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty, !searching else { return }
        let kind = kind
        searching = true
        error = nil
        stopPreview()
        Task {
            var found: [AudioSearch.Result] = []
            do {
                found = try await AudioSearch.search(w, kind: kind)
            } catch {
                self.error = error.localizedDescription
            }
            Self.lastWords[kind] = w
            Self.lastResults[kind] = found
            if self.kind == kind { results = found }     // (unless the other tab was picked meanwhile)
            searching = false
            #if DEBUG
            // Test switch: -testAudioSearchPick <n> then adds the nth result.
            if let n = Int(UserDefaults.app.string(forKey: "testAudioSearchPick") ?? ""), found.indices.contains(n) {
                insert(found[n])
            }
            #endif
        }
    }

    private func insert(_ result: AudioSearch.Result) {
        stopPreview()
        inserting = result.id
        error = nil
        let kind = kind
        Task {
            do {
                try await session.insertSearchedAudio(result, kind: kind, at: request.time)
                dismiss()
            } catch {
                self.error = "Couldn't download that file: \(error.localizedDescription) Try another one."
            }
            inserting = nil
        }
    }
}
