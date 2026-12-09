import AppKit
import SwiftUI
import EditorCore

/// The teleprompter's window (REC-011): floats over everything, near the top of the screen
/// (close to the camera) unless moved, and is never in a screen recording.
@MainActor
final class TeleprompterWindow: NSObject, NSWindowDelegate {
    private let panel: NSPanel
    private let onClose: () -> Void

    init(prompter: Teleprompter, onClose: @escaping () -> Void) {
        self.onClose = onClose
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 760, height: Self.height),
                        styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        super.init()
        panel.title = "Teleprompter"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false           // stays while you work in another app
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.minSize = NSSize(width: 360, height: 160)
        // Left out of every screen capture, this app's own recordings and any other app's.
        panel.sharingType = .none
        #if DEBUG
        // -testTeleprompterVisible YES: can be screenshotted, for live tests.
        if UserDefaults.standard.bool(forKey: "testTeleprompterVisible") { panel.sharingType = .readOnly }
        #endif
        panel.contentView = NSHostingView(rootView: TeleprompterView(prompter: prompter))
        panel.delegate = self
        // Top middle of the screen, under the floating record control, unless moved before.
        // (The name changed with the default height, so an older, smaller saved frame is ignored.)
        if !panel.setFrameUsingName(Self.frameName), let screen = NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.midX - 380, y: f.maxY - 70 - Self.height))
        }
        panel.setFrameAutosaveName(Self.frameName)
    }

    /// The default height: room for several sentences at the default text size.
    static let height: CGFloat = 560
    static let frameName = "Teleprompter2"

    func show() { panel.orderFrontRegardless() }

    func close() {
        panel.delegate = nil
        panel.close()
    }

    func windowWillClose(_ notification: Notification) { onClose() }
}

/// The script, large, with the sentence being read near the top; then the controls.
struct TeleprompterView: View {
    @Bindable var prompter: Teleprompter
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if prompter.isEditing {
                editor
            } else {
                reading
            }
            Divider()
            controls
        }
        .background(Color.black)
        .foregroundStyle(.white)
    }

    // MARK: Typing the script

    @State private var draft = ""

    private var editor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Paste or type what you'll say. Each sentence scrolls up as you say it; an empty line starts a new paragraph.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            TextEditor(text: $draft)
                .font(.system(size: 15))
                .scrollContentBackground(.hidden)
                .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 6))
        }
        .padding(10)
        .onAppear { draft = prompter.text }
        .onChange(of: draft) { prompter.setText(draft) }
    }

    // MARK: Reading

    private var reading: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: prompter.fontSize * 0.35) {
                        // Room above, so the first sentence can sit at the reading line.
                        Color.clear.frame(height: geo.size.height * 0.2)
                        ForEach(prompter.script.chunks.indices, id: \.self) { i in
                            Text(chunkText(i))
                                .font(.system(size: prompter.fontSize, weight: .semibold))
                                .lineSpacing(prompter.fontSize * 0.15)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, prompter.script.startsParagraph[i] && i > 0 ? prompter.fontSize * 0.6 : 0)
                                .contentShape(Rectangle())
                                .onTapGesture { prompter.jump(toChunk: i) }
                                .id(i)
                        }
                        Color.clear.frame(height: geo.size.height * 0.8)
                    }
                    .padding(.horizontal, 24)
                }
                .scaleEffect(x: prompter.mirrored ? -1 : 1, y: 1)
                .onChange(of: prompter.currentChunk, initial: true) {
                    withAnimation(.easeInOut(duration: 0.4)) {
                        proxy.scrollTo(prompter.currentChunk, anchor: UnitPoint(x: 0, y: 0.2))
                    }
                }
                .onChange(of: prompter.fontSize) { proxy.scrollTo(prompter.currentChunk, anchor: UnitPoint(x: 0, y: 0.2)) }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.downArrow) { prompter.nudge(1); return .handled }
        .onKeyPress(.upArrow) { prompter.nudge(-1); return .handled }
        .onAppear { focused = true }
    }

    /// A sentence: said words dimmed, the next word marked, the rest bright. Sentences already
    /// read are dim, those to come a little softer than the current one.
    private func chunkText(_ i: Int) -> AttributedString {
        let range = prompter.script.chunks[i]
        let current = prompter.currentChunk
        let next = Int(prompter.position)
        var out = AttributedString()
        for w in range {
            var word = AttributedString(prompter.script.words[w].text + (w + 1 < range.upperBound ? " " : ""))
            if i < current || w < next {
                word.foregroundColor = Color.white.opacity(0.35)
            } else if i == current {
                word.foregroundColor = .white
                if w == next, prompter.pace == .voice { word.foregroundColor = Color(Theme.accent) }
            } else {
                word.foregroundColor = Color.white.opacity(0.7)
            }
            out += word
        }
        return out
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: 10) {
            Button(prompter.isEditing ? "Done" : "Edit Script") {
                prompter.isEditing.toggle()
                if !prompter.isEditing { focused = true }
            }
            .disabled(prompter.isEditing && prompter.isEmpty)
            if !prompter.isEditing {
                Picker("", selection: $prompter.pace) {
                    ForEach(Teleprompter.Pace.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .labelsHidden().fixedSize()
                if prompter.pace == .steady {
                    Slider(value: $prompter.wordsPerMinute, in: 80...220, step: 10).frame(width: 90)
                        .help("Reading speed")
                    Text("\(Int(prompter.wordsPerMinute)) wpm").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                } else if let note = prompter.listeningNote {
                    Text(note).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                        .help(note)
                }
                Spacer(minLength: 4)
                Button { prompter.backToStart() } label: { Image(systemName: "backward.end.fill") }
                    .help("Back to the start")
                Button { prompter.nudge(-1) } label: { Image(systemName: "chevron.up") }
                    .help("Back a sentence (↑)")
                Button { prompter.nudge(1) } label: { Image(systemName: "chevron.down") }
                    .help("On a sentence (↓)")
                Button { prompter.fontSize = max(18, prompter.fontSize - 4) } label: { Image(systemName: "textformat.size.smaller") }
                    .help("Smaller text")
                Button { prompter.fontSize = min(96, prompter.fontSize + 4) } label: { Image(systemName: "textformat.size.larger") }
                    .help("Larger text")
                Toggle(isOn: $prompter.mirrored) { Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right") }
                    .toggleStyle(.button)
                    .help("Mirror the text, for a teleprompter glass in front of the camera")
            } else {
                Spacer()
            }
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color(white: 0.1))
    }
}
