import AppKit
import SwiftUI
import EditorCore

/// The small bar that appears over words selected in the transcript (QUICK-009): the common
/// things to do with a stretch of speech, one click each. Every action
/// also has a key (shown in its tooltip and as a hint), so it never has to be clicked:
/// T title, C captions, Z zoom, ; combos, ⌘K Ask AI.
///
/// It's a view placed inside the transcript (TranscriptTextView+SelectionPopup.swift), so it
/// scrolls with the text and never takes keyboard focus from it.
struct SelectionPopup: View {
    let session: EditorSession
    /// Called before each action: the transcript hides the popup and keeps keyboard focus.
    let willAct: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            action("Title", icon: "textformat", key: "T", help: "Add a title over these words") { session.addTitle() }
                .disabled(!session.canAddTitle)
            action("Captions", icon: "captions.bubble", key: "C", help: "Add captions to these words") { session.addCaptionsToSelection() }
                .disabled(!session.canAddCaptions)
            action(session.selectionIsZoomed ? "Unzoom" : "Zoom", icon: "plus.magnifyingglass", key: "Z",
                   help: session.selectionIsZoomed ? "Take the zoom off these words"
                                                   : "Zoom in while these words play (\(EditorSession.zoomName(EditorSession.defaultZoom.amount)))") {
                session.toggleZoomOnSelection()
            }
            action("Record", icon: "rectangle.dashed.badge.record", key: nil,
                   help: "Record your screen over these words while they play") { session.recordScreenOverSelection() }
            action("Animate", icon: "wand.and.stars", key: nil,
                   help: "Have the AI make an animation over these words, in your animation style") { session.openAnimate() }
            combos
            divider
            action("Ask AI", icon: "sparkles", key: "⌘K", help: "Tell the AI what to do with these words") {
                session.commandBarShown = true
            }
        }
        .padding(3)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(Theme.separator)))
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        .controlSize(.small)
        .fixedSize()
    }

    private var divider: some View {
        Rectangle().fill(Color(Theme.separator)).frame(width: 1, height: 16).padding(.horizontal, 2)
    }

    private func action(_ title: String, icon: String, key: String?, help: String, _ run: @escaping () -> Void) -> some View {
        Button {
            willAct()
            run()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                Text(title)
            }
            .font(.system(size: 11.5))
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(PopupButtonStyle())
        .help(key.map { "\(help) (\($0))" } ?? help)
    }

    /// The most used combos, fitted to the selection when inserted, and the full palette.
    private var combos: some View {
        Menu {
            let list = session.popupCombos()
            if list.isEmpty { Text("No combos yet: select items and choose Save as Combo (⇧⌘S)") }
            ForEach(list) { combo in
                Button(combo.name) { willAct(); session.insertCombo(combo.id) }
            }
            Divider()
            Button("All Combos…  ;") { willAct(); session.comboPaletteShown = true }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "square.stack.3d.up")
                Text("Combos")
            }
            .font(.system(size: 11.5))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .padding(.horizontal, 6)
        .help("Insert a combo fitted to these words (;)")
    }
}

/// A flat button that highlights under the pointer, as in a toolbar.
private struct PopupButtonStyle: ButtonStyle {
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? Color(Theme.label) : Color(Theme.secondaryLabel).opacity(0.6))
            .background(RoundedRectangle(cornerRadius: 5).fill(
                configuration.isPressed ? Color(Theme.accentFill) : hovering && isEnabled ? Color(Theme.fieldFill) : .clear))
            .onHover { hovering = $0 }
    }
}
