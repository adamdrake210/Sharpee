import SwiftUI
import AVFoundation
import EditorCore

/// Shows the B-roll search sheet while `session.brollSearchTime` is set.
struct BrollSearchPrompt: ViewModifier {
    @Bindable var session: EditorSession

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { session.brollSearchTime != nil },
                                           set: { if !$0 { session.brollSearchTime = nil } })) {
            BrollSearchSheet(session: session, time: session.brollSearchTime ?? session.playhead)
        }
    }
}

/// Insert B-roll…: type what the clip should show ("baby crying"), hover a clip to watch it,
/// click to put it over the video at the chosen spot, muted, until the end of that sentence.
struct BrollSearchSheet: View {
    let session: EditorSession
    /// Where the picked clip goes (timeline seconds).
    let time: Double

    /// The last search, so reopening the sheet shows it again.
    @MainActor static var lastWords = ""
    @MainActor static var lastResults: [BrollSearch.Result] = []

    @State private var words = BrollSearchSheet.lastWords
    @State private var results = BrollSearchSheet.lastResults
    @State private var searching = false
    @State private var inserting: BrollSearch.Result.ID?
    @State private var hovered: BrollSearch.Result.ID?
    @State private var error: String?
    /// Whether a Pixabay or Coverr key is saved (read once when the sheet opens).
    @State private var hasKey = BrollSearch.hasAnyKey
    @State private var keyDraft = ""
    @FocusState private var fieldFocused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Insert B-roll at \(Self.clock(time))").font(.system(size: 15, weight: .semibold))
                Spacer()
                if searching { ProgressView().controlSize(.small) }
                // Pixabay and Coverr ask apps to show where the clips come from.
                Link("Videos from Pixabay", destination: URL(string: "https://pixabay.com/videos/")!)
                    .font(.system(size: 11))
                Link("Videos by Coverr", destination: URL(string: "https://coverr.co")!)
                    .font(.system(size: 11))
            }
            if hasKey { searchArea } else { keyArea }
            HStack(alignment: .firstTextBaseline) {
                Text("Free to use in monetised videos, no credit needed. Clips go on a video overlay layer with their sound off.")
                    .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if hasKey {
                    Button("Change Key…") { keyDraft = ""; hasKey = false }
                        .buttonStyle(.link).font(.system(size: 11))
                }
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 760, height: 580)
        .onAppear {
            fieldFocused = true
            #if DEBUG
            // Test switch: -testBrollSearch <words> searches straight away.
            if let w = UserDefaults.app.string(forKey: "testBrollSearch"), results.isEmpty, hasKey { words = w; search() }
            #endif
        }
        .disabled(inserting != nil)
    }

    /// The first time: where to get a free key, and a box to paste it in.
    private var keyArea: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("B-roll comes from Pixabay (and Coverr, if you add its key in Settings ▸ API Keys), which need a free API key.")
                .font(.system(size: 13))
            Text("1. Sign up or log in at pixabay.com, then open the API page: your key is shown there (in the \"key\" parameter).\n2. Copy the key and paste it here. It's kept in your Keychain, like the Anthropic key.")
                .font(.system(size: 12)).foregroundStyle(Color(Theme.secondaryLabel))
                .fixedSize(horizontal: false, vertical: true)
            Link("Open pixabay.com/api/docs", destination: URL(string: "https://pixabay.com/api/docs/")!)
                .font(.system(size: 12))
            HStack {
                SecureField("Pixabay API key", text: $keyDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(saveKey)
                Button("Save Key", action: saveKey)
                    .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Spacer()
        }
    }

    private var searchArea: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                TextField("Search stock video, e.g. baby crying, Prague tram, coffee pour", text: $words)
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
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 10)], spacing: 10) {
                    ForEach(results) { result in tile(result) }
                }
                .padding(2)
            }
            .overlay {
                if results.isEmpty && !searching && error == nil {
                    Text(Self.lastWords.isEmpty ? "Results show here. Hover a clip to play it." : "No clips found. Try other words (English works best).")
                        .font(.system(size: 12)).foregroundStyle(Color(Theme.secondaryLabel))
                }
            }
        }
    }

    /// A clip: its still (playing while the pointer is over it), length and who filmed it.
    private func tile(_ result: BrollSearch.Result) -> some View {
        Button {
            insert(result)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                // A fixed-size box with the still drawn over it, so a wide still can't widen the tile.
                Color(Theme.fieldFill)
                    .frame(height: 100)
                    .frame(maxWidth: .infinity)
                    .overlay {
                        AsyncImage(url: result.thumbnailURL) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.clear
                        }
                    }
                    .overlay {
                        if hovered == result.id, let preview = result.previewURL { LoopingPreview(url: preview) }
                    }
                    .clipped()
                    .overlay(alignment: .bottomTrailing) {
                        Text(Self.clock(result.duration))
                            .font(.system(size: 10, design: .monospaced))
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
                            .foregroundStyle(.white)
                            .padding(4)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay {
                        if inserting == result.id { ProgressView().controlSize(.small) }
                    }
                Text(result.credit.title).font(.system(size: 11.5)).lineLimit(1)
                Text(result.credit.creator.map { "\($0) · \(result.source.name)" } ?? result.source.name)
                    .font(.system(size: 10.5)).foregroundStyle(Color(Theme.secondaryLabel)).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = result.id } else if hovered == result.id { hovered = nil }
        }
        .help("\(result.credit.title), from \(result.source.name)\(result.credit.creator.map { ", filmed by \($0)" } ?? ""). Click to insert.")
    }

    private func saveKey() {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        BrollSearch.saveKey(key)
        keyDraft = ""
        hasKey = true
        error = nil
        fieldFocused = true
    }

    private func search() {
        let w = words.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty, !searching else { return }
        searching = true
        error = nil
        Task {
            do {
                results = try await BrollSearch.search(w, portrait: session.wantsPortraitBroll)
            } catch {
                results = []
                self.error = error.localizedDescription
                if case BrollSearch.SearchError.badKey = error { hasKey = false }
            }
            Self.lastWords = w
            Self.lastResults = results
            searching = false
            #if DEBUG
            // Test switch: -testBrollSearchPick <n> then inserts the nth clip.
            if let n = Int(UserDefaults.app.string(forKey: "testBrollSearchPick") ?? ""), results.indices.contains(n) {
                insert(results[n])
            }
            #endif
        }
    }

    private func insert(_ result: BrollSearch.Result) {
        inserting = result.id
        hovered = nil
        error = nil
        Task {
            do {
                try await session.insertBroll(result, at: time)
                if result.source == .coverr { Task { await CoverrSearch.reportUse(result.sourceID) } }
                dismiss()
            } catch {
                self.error = "Couldn't download that clip: \(error.localizedDescription) Try another one."
            }
            inserting = nil
        }
    }

    /// "1:05" for 65 seconds.
    static func clock(_ t: Double) -> String {
        let s = Int(t.rounded(.down))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// A small muted video that plays on a loop (the clip under the pointer). AVPlayerLooper
/// replays it seamlessly; the player stops when the view goes away.
private struct LoopingPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PreviewView {
        let view = PreviewView()
        let player = AVQueuePlayer()
        player.isMuted = true
        context.coordinator.looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspectFill
        player.play()
        return view
    }

    func updateNSView(_ view: PreviewView, context: Context) {}

    static func dismantleNSView(_ view: PreviewView, coordinator: Coordinator) {
        view.playerLayer.player?.pause()
        view.playerLayer.player = nil
        coordinator.looper = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var looper: AVPlayerLooper? }

    /// An NSView whose layer is an AVPlayerLayer.
    final class PreviewView: NSView {
        let playerLayer = AVPlayerLayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer = playerLayer
        }
        required init?(coder: NSCoder) { fatalError("not used") }
    }
}
