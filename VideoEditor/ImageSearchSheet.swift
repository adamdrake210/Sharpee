import SwiftUI
import EditorCore

/// Shows the image search sheet while `session.imageSearchTime` is set.
struct ImageSearchPrompt: ViewModifier {
    @Bindable var session: EditorSession

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { session.imageSearchTime != nil },
                                           set: { if !$0 { session.imageSearchTime = nil } })) {
            ImageSearchSheet(session: session, time: session.imageSearchTime ?? session.playhead)
        }
    }
}

/// Insert Image… (OVL-007/008): type a word, pick a picture, and it goes onto the video at
/// the chosen spot until the end of that sentence, with its credit kept for the description.
struct ImageSearchSheet: View {
    let session: EditorSession
    /// Where the picked image goes (timeline seconds).
    let time: Double

    /// The last search, so reopening the sheet shows it again.
    @MainActor static var lastWords = ""
    @MainActor static var lastResults: [ImageSearch.Result] = []

    @State private var words = ImageSearchSheet.lastWords
    @State private var results = ImageSearchSheet.lastResults
    @State private var searching = false
    @State private var inserting: ImageSearch.Result.ID?
    @State private var error: String?
    @FocusState private var fieldFocused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Insert Image at \(formatTime(time))").font(.system(size: 15, weight: .semibold))
                Spacer()
                if searching { ProgressView().controlSize(.small) }
            }
            HStack(spacing: 8) {
                TextField("Search free images, e.g. devil, Prague, coffee", text: $words)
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
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 10)], spacing: 10) {
                    ForEach(results) { result in tile(result) }
                }
                .padding(2)
            }
            .frame(minHeight: 380)
            .overlay {
                if results.isEmpty && !searching && error == nil {
                    Text(Self.lastWords.isEmpty ? "Results show here." : "No images found. Try other words, or English ones.")
                        .font(.system(size: 12)).foregroundStyle(Color(Theme.secondaryLabel))
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text("From Openverse: only images free to use in monetised videos. Credits for the description: Transcript ▸ Copy ▸ Image Credits.")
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
            fieldFocused = true
            #if DEBUG
            // Test switch: -testImageSearch <words> searches straight away.
            if let w = UserDefaults.app.string(forKey: "testImageSearch"), results.isEmpty { words = w; search() }
            #endif
        }
        .disabled(inserting != nil)
    }

    /// A result: the preview, its title, and who made it under which licence. Click to insert.
    private func tile(_ result: ImageSearch.Result) -> some View {
        Button {
            insert(result)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                // A fixed-size box with the preview drawn over it, so a wide image can't widen the tile.
                Color(Theme.fieldFill)
                    .frame(height: 110)
                    .frame(maxWidth: .infinity)
                    .overlay {
                        AsyncImage(url: result.thumbnailURL) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.clear
                        }
                    }
                    .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay {
                    if inserting == result.id { ProgressView().controlSize(.small) }
                }
                Text(result.credit.title.isEmpty ? "Untitled" : result.credit.title)
                    .font(.system(size: 11.5)).lineLimit(1)
                Text([result.credit.creator, result.credit.licenseName].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 10.5)).foregroundStyle(Color(Theme.secondaryLabel)).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(result.credit.line)
    }

    private func search() {
        let w = words.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty, !searching else { return }
        searching = true
        error = nil
        Task {
            do {
                results = try await ImageSearch.search(w)
            } catch {
                results = []
                self.error = error.localizedDescription
            }
            Self.lastWords = w
            Self.lastResults = results
            searching = false
            #if DEBUG
            // Test switch: -testImageSearchPick <n> then inserts the nth result.
            if let n = Int(UserDefaults.app.string(forKey: "testImageSearchPick") ?? ""), results.indices.contains(n) {
                insert(results[n])
            }
            #endif
        }
    }

    private func insert(_ result: ImageSearch.Result) {
        inserting = result.id
        error = nil
        Task {
            do {
                try await session.insertSearchedImage(result, at: time)
                dismiss()
            } catch {
                self.error = "Couldn't download that image: \(error.localizedDescription) Try another one."
            }
            inserting = nil
        }
    }

    /// "1:05" for 65 seconds.
    private func formatTime(_ t: Double) -> String {
        let s = Int(t.rounded(.down))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
