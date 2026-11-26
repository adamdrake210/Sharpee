import SwiftUI
import AppKit
import EditorCore

@main
struct VideoEditorApp: App {
    // One editor session for now (the sample project). Opening real projects comes with the
    // start window and import.
    @State private var session = EditorSession.sample()

    var body: some Scene {
        WindowGroup {
            EditorRootView(session: session)
                .frame(minWidth: 1200, minHeight: 760)
        }
        .defaultSize(width: 1512, height: 982)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { EditorCommands(session: session) }
    }
}

/// The window content: the split layout, the toolbar and the error alert.
struct EditorRootView: View {
    @Bindable var session: EditorSession

    var body: some View {
        EditorSplitView(session: session)
            .ignoresSafeArea(.container, edges: .bottom)
            .toolbar { EditorToolbar(session: session) }
            .onAppear {
                // Wait a moment so this runs after macOS restores the saved window frame.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    LaunchOptions.apply(to: NSApp.windows.first { $0.isVisible })
                }
            }
            .alert("Can't do that", isPresented: Binding(get: { session.lastError != nil },
                                                         set: { if !$0 { session.lastError = nil } })) {
                Button("OK") { session.lastError = nil }
            } message: {
                Text(session.lastError ?? "")
            }
    }
}

/// Menu-bar commands and their shortcuts (handoff §8). Single-key shortcuts that must not fire
/// while typing (S, J, K, L, Delete…) are handled by the transcript and timeline views instead.
struct EditorCommands: Commands {
    let session: EditorSession

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button(session.editor.undoLabel.map { "Undo \($0)" } ?? "Undo") { session.undo() }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!session.editor.canUndo)
            Button("Redo") { session.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!session.editor.canRedo)
        }
        CommandMenu("Edit Video") {
            Button("Split at Playhead") { session.splitAtPlayhead() }
            Divider()
            Button("Bring Layer Forward") { session.moveSelectedLayer(.forward) }
                .keyboardShortcut("]", modifiers: .shift)
            Button("Send Layer Backward") { session.moveSelectedLayer(.backward) }
                .keyboardShortcut("[", modifiers: .shift)
            Button("Bring Layer to Front") { session.moveSelectedLayer(.toFront) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Send Layer to Back") { session.moveSelectedLayer(.toBack) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
        }
        CommandGroup(after: .sidebar) {
            Button("Toggle Library") { session.libraryVisible.toggle() }
                .keyboardShortcut("s", modifiers: [.command, .control])
            Button("Toggle Inspector") { session.inspectorVisible.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .option])
            Button("Toggle Transcript / Timeline Focus") {
                session.focusedPane = session.focusedPane == .transcript ? .timeline : .transcript
            }
            .keyboardShortcut("`", modifiers: .control)
        }
    }
}

/// Launch options for testing and screenshots, e.g.
/// `VideoEditor -windowSize 1512x982 -appearance light`.
/// (A tiling window manager such as Amethyst will override the window size.)
enum LaunchOptions {
    static func apply(to window: NSWindow?) {
        let defaults = UserDefaults.standard
        if let size = defaults.string(forKey: "windowSize")?.split(separator: "x").compactMap({ Double($0) }),
           size.count == 2, let window {
            window.setFrame(NSRect(x: 80, y: 80, width: size[0], height: size[1]), display: true)
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
        switch defaults.string(forKey: "appearance") {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
    }
}
