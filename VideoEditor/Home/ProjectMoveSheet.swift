import SwiftUI

/// The sheet while a project moves between this Mac and the drive (with Cancel), and the
/// alert when a move can't happen. On the window, so it shows over home and the editor.
struct ProjectMovePrompt: ViewModifier {
    @Bindable var app: AppState

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(get: { app.moving != nil }, set: { _ in })) {
                if let move = app.moving { ProjectMoveSheet(move: move) { app.cancelMove() } }
            }
            .alert("Can't move the project", isPresented: Binding(get: { app.moveError != nil },
                                                                  set: { if !$0 { app.moveError = nil } })) {
                Button("OK") { app.moveError = nil }
            } message: {
                Text(app.moveError ?? "")
            }
    }
}

struct ProjectMoveSheet: View {
    let move: ProjectMove
    let cancel: () -> Void

    private var title: String {
        "Moving \"\(move.name)\" to the \(move.to == .drive ? "drive" : "computer")"
    }

    /// "3.2 GB of 9.6 GB" while copying the project.
    private var detail: String {
        guard move.step == "Copying" else { return move.step + "…" }
        let done = Int64(Double(move.total) * move.progress)
        return "\(ByteCountFormatter.string(fromByteCount: done, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: move.total, countStyle: .file))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: move.to.symbol).font(.headline)
            ProgressView(value: move.progress)
            Text(detail).font(.system(size: 12).monospacedDigit()).foregroundStyle(Color(Theme.secondaryLabel))
            Text("The original goes to the Bin once every file has arrived whole.")
                .font(.system(size: 11)).foregroundStyle(Color(Theme.secondaryLabel))
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .interactiveDismissDisabled()
    }
}
