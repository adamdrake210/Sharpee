import SwiftUI
import AppKit
import EditorCore

/// The transcript pane (handoff §3.3): a 36 pt SwiftUI header over the custom AppKit body.
struct TranscriptPane: View {
    let session: EditorSession

    var body: some View {
        VStack(spacing: 0) {
            TranscriptHeader(session: session)
            if session.findBarShown { FindBar(session: session) }
            TranscriptBody(session: session)
                .overlay { if session.video.spine.isEmpty && session.packageURL != nil { EmptyProjectGuide(session: session) } }
        }
        .background(Color(Theme.contentBackground))
    }
}

/// "Transcript · 2,814 words · EN + CS detected" with Pauses…, Find and Copy script.
/// Kept as its own view so it only redraws when the project or focus changes, never on
/// playhead ticks.
struct TranscriptHeader: View {
    let session: EditorSession
    @State private var width: CGFloat = 0
    /// Double-clicking the header maximises the pane (handoff §7). The window layout owns pane
    /// sizes, so for now this is only a hook: flip the flag; the split view will observe it later.
    @State private var isMaximised = false
    @State private var showPauses = false

    private var summary: String {
        let (words, languages) = Script.summary(project: session.project, video: session.video, resolved: session.resolved)
        let count = words.formatted(.number)
        let langs = languages.map(\.tag).joined(separator: " + ")
        return langs.isEmpty ? "\(count) words" : "\(count) words · \(langs) detected"
    }

    var body: some View {
        let focused = session.focusedPane == .transcript
        HStack(spacing: 10) {
            Text("Transcript")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(Theme.label))
            if width > 480 {
                Text(summary)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(Theme.secondaryLabel))
                    .lineLimit(1)
            }
            WordsFromMenu(session: session, compact: width < 560)
            Spacer(minLength: 4)
            HeaderButton(title: "Select All", symbol: "selection.pin.in.out", compact: width < 400) {
                session.selectAllWords()
            }
            .help("Select every word (⌘A), e.g. to add subtitles to the whole video")
            HeaderButton(title: "Pauses…", symbol: "pause", compact: width < 400) {
                showPauses = true
            }
            .popover(isPresented: $showPauses, arrowEdge: .bottom) { PausesPopover(session: session) }
            .help("Shorten or remove long pauses")
            HeaderButton(title: "Find", symbol: "magnifyingglass", compact: width < 400) {
                session.findBarShown.toggle()
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .help("Find & replace in the transcript (⇧⌘F)")
            // Copy: the script as plain text (TXT-003), or YouTube chapters from the titles (TXT-004).
            Menu {
                Button("Copy Script") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(session.scriptPlainText, forType: .string)
                }
                Button("Copy YouTube Chapters (\(session.chapters.count))") { session.copyChapters() }
                // Credits for searched images, music and sounds (TXT-008).
                Button("Copy Credits (\(session.imageCredits.count))") { session.copyImageCredits() }
                Button("Copy Chapters and Credits") { session.copyChaptersAndCredits() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "doc.on.doc").font(.system(size: 11.5))
                    if width >= 400 { Text("Copy").font(.system(size: 12)) }
                }
                .foregroundStyle(Color(Theme.secondaryLabel))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .fixedSize()
            .padding(.horizontal, 4)
            .help("Copy the edited script, or YouTube chapters and credits for the description")
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .frame(height: Theme.transcriptHeaderHeight)
        // Double-click on the empty parts of the header (buttons keep their own clicks).
        .background(
            Color.clear.contentShape(Rectangle())
                .onTapGesture(count: 2) { isMaximised.toggle() }
        )
        .overlay(alignment: .bottom) {
            // The focused pane gets a subtle accent line along its header (handoff §7).
            Rectangle()
                .fill(focused ? Color(Theme.accent).opacity(0.55) : Color(Theme.separatorSubtle))
                .frame(height: focused ? 2 : 1)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// A borderless header button: SF Symbol + label in 12 pt secondary (mockup), icon-only when narrow.
private struct HeaderButton: View {
    let title: String
    let symbol: String
    var compact = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11.5))
                if !compact { Text(title).font(.system(size: 12)) }
            }
            .foregroundStyle(Color(Theme.secondaryLabel))
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? Color(Theme.fieldFill) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
    }
}

/// Hosts `TranscriptTextView` in a scroll view. The view follows the session by itself (see
/// `observeSession`), so SwiftUI never needs to push updates here.
struct TranscriptBody: NSViewRepresentable {
    let session: EditorSession

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.contentBackground
        scroll.borderType = .noBorder

        let text = TranscriptTextView(session: session)
        // The clip view stretches the document's width to fit; the view sets its own height.
        text.autoresizingMask = [.width]
        text.frame = CGRect(x: 0, y: 0, width: scroll.contentSize.width, height: 100)
        scroll.documentView = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}
}


/// An empty project (just made with New Project): how to put something in it.
struct EmptyProjectGuide: View {
    let session: EditorSession
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "film.stack").font(.system(size: 38)).foregroundStyle(Color(Theme.secondaryLabel))
            Text("This project is empty").font(.system(size: 16, weight: .semibold))
            Text("Drop videos anywhere in the window, add them from a folder, or record yourself.")
                .font(.system(size: 12)).foregroundStyle(Color(Theme.secondaryLabel))
                .multilineTextAlignment(.center)
            HStack {
                Button { app.addVideo() } label: { Label("Add Video…", systemImage: "plus") }
                    .help("⌘I")
                Button { session.recorderShown = true } label: { Label("Record with Camera…", systemImage: "record.circle") }
            }
            .controlSize(.large)
            Text("Library videos and images can also be dragged onto the timeline.")
                .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(Theme.contentBackground))
    }
}

/// "Words from: Video ▾": which sound the transcript shows. The video's own sound (the scenes),
/// or a voiceover on a sound layer, e.g. footage with its sound muted and a voiceover over
/// it. Only shown when there's a voiceover to choose.
private struct WordsFromMenu: View {
    let session: EditorSession
    var compact = false

    var body: some View {
        let choices = session.transcriptLayerChoices
        let current = session.transcriptLayer
        if !choices.isEmpty || current != nil {
            Menu {
                Section("The transcript shows the words of") {
                    Toggle("The video's own sound", isOn: Binding(get: { current == nil },
                                                                  set: { if $0 { session.setTranscriptLayer(nil) } }))
                    ForEach(choices) { layer in
                        Toggle(layer.name, isOn: Binding(get: { current?.id == layer.id },
                                                         set: { if $0 { session.setTranscriptLayer(layer) } }))
                    }
                }
                Section {
                    Toggle("Mute the Video's Own Sound", isOn: Binding(get: { session.videoSoundMuted },
                                                                       set: { session.setVideoSoundMuted($0) }))
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: current == nil ? "film" : "mic.fill").font(.system(size: 11))
                    Text(compact ? (current?.name ?? "Video") : "Words from: \(current?.name ?? "Video")")
                        .font(.system(size: 12))
                }
                .foregroundStyle(current == nil ? Color(Theme.secondaryLabel) : Color(Theme.accent))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .fixedSize()
            .help(current == nil
                  ? "The transcript shows the video's own words. Choose a voiceover to see and edit its words instead"
                  : "The transcript shows the words of \(current!.name). Deleting words cuts them from it, not from the video")
        }
    }
}
