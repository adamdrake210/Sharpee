import SwiftUI
import EditorCore

/// The transcript pane (handoff §3.3). Placeholder until the custom AppKit view lands.
struct TranscriptPane: View {
    let session: EditorSession
    var body: some View {
        Text("Transcript").frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(Theme.contentBackground))
    }
}
