import SwiftUI
import EditorCore

/// The timeline pane (handoff §3.5). Placeholder until the custom AppKit view lands.
struct TimelinePane: View {
    let session: EditorSession
    var body: some View {
        Text("Timeline").frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(Theme.contentBackground))
    }
}
