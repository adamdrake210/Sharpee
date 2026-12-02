import SwiftUI
import EditorCore

// Markers with instructions (FLOW-002): the note sheet (M) and the list in the sidebar.

extension View {
    /// The sheet for typing a marker's note (`EditorSession.markerDraft`).
    func markerNoteSheet(_ session: EditorSession) -> some View {
        sheet(item: Binding(get: { session.markerDraft }, set: { if $0 == nil { session.cancelMarkerDraft() } })) { _ in
            MarkerNoteSheet(session: session)
        }
    }
}

/// "What should happen here?": one text box; Return saves, Escape cancels. macOS dictation
/// (Edit ▸ Start Dictation, or the dictation key) works in it, so a note can be spoken.
struct MarkerNoteSheet: View {
    let session: EditorSession
    @State private var note = ""
    @FocusState private var focused: Bool

    var body: some View {
        let draft = session.markerDraft
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "flag.fill").foregroundStyle(Color(Theme.marker))
                Text(draft?.isNew == false ? "Marker at \(Timecode.string(draft?.time ?? 0, decimals: 1))"
                                           : "New marker at \(Timecode.string(draft?.time ?? 0, decimals: 1))")
                    .font(.system(size: 13, weight: .semibold))
            }
            TextField("What should happen here? e.g. \"title: Why Czech is hard + boom\"", text: $note, axis: .vertical)
                .lineLimit(2...6)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(save)
            Text("Return saves · Esc cancels · Run Markers (in the sidebar) has Claude do them all. Notes can be dictated (Edit ▸ Start Dictation).")
                .font(.system(size: 10.5)).foregroundStyle(Color(Theme.secondaryLabel))
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if draft?.isNew == false {
                    Button("Delete Marker", role: .destructive) {
                        guard let id = draft?.id else { return }
                        session.markerDraft = nil
                        session.deleteMarkers([id])
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) { session.cancelMarkerDraft() }
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 460)
        .onAppear {
            note = draft?.note ?? ""
            focused = true
        }
    }

    private func save() {
        session.markerDraft?.note = note
        session.saveMarkerDraft()
    }
}

/// The marker list in the sidebar: each marker's time, note and state (to do, done, couldn't
/// do, with Claude's reply). Click one to go there; right-click to edit or delete it.
struct MarkersSection: View {
    let session: EditorSession
    @State private var expanded = true

    var body: some View {
        let markers = session.placedMarkers
        DisclosureGroup(isExpanded: $expanded) {
            if markers.isEmpty {
                Text("Press M while watching to drop a marker with an instruction.")
                    .foregroundStyle(.secondary).font(.system(size: 12))
            }
            ForEach(markers, id: \.marker.id) { placed in
                MarkerRow(session: session, marker: placed.marker, time: placed.time)
            }
            if !markers.isEmpty {
                HStack(spacing: 8) {
                    Button {
                        session.runMarkers()
                    } label: {
                        Label(session.markersToDo == 0 ? "Run Markers" : "Run \(session.markersToDo) Marker\(session.markersToDo == 1 ? "" : "s")",
                              systemImage: "sparkles")
                    }
                    .disabled(session.markersToDo == 0 || session.assistant.isRunning)
                    .help("Claude carries out every marker still to do, as one undo step")
                    if markers.contains(where: { $0.marker.status == .done }) {
                        Button("Clear Done") { session.clearDoneMarkers() }
                            .help("Remove the markers that are done")
                    }
                }
                .controlSize(.small)
                .padding(.vertical, 2)
            }
        } label: {
            LibrarySectionRow(name: "Markers", symbol: "flag", count: markers.count)
        }
    }
}

struct MarkerRow: View {
    let session: EditorSession
    let marker: Marker
    let time: Double

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color).font(.system(size: 12)).frame(width: 14).padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(Timecode.string(time, decimals: 1)).monospacedDigit()
                        .foregroundStyle(Color(Theme.secondaryLabel)).font(.system(size: 11))
                    Text(marker.note).font(.system(size: 12)).lineLimit(3)
                }
                if let reply = marker.reply {
                    Text(reply).font(.system(size: 11)).lineLimit(4)
                        .foregroundStyle(marker.status == .failed ? Color.orange : Color(Theme.secondaryLabel))
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { session.seek(to: time) }
        .onTapGesture(count: 2) { session.editMarker(marker.id) }
        .contextMenu {
            Button("Edit Note…") { session.editMarker(marker.id) }
            if marker.status != .todo { Button("Do Again") { session.resetMarker(marker.id) } }
            Divider()
            Button("Delete Marker") { session.deleteMarkers([marker.id]) }
        }
        .help(marker.status == .todo ? "To do · double-click to edit" : marker.status == .done ? "Done" : "Couldn't be done")
    }

    private var symbol: String {
        switch marker.status {
        case .todo: "flag"
        case .done: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }
    private var color: Color {
        switch marker.status {
        case .todo: Color(Theme.marker)
        case .done: .green
        case .failed: .orange
        }
    }
}
