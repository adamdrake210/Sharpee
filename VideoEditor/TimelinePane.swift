import SwiftUI
import EditorCore

/// The timeline pane (handoff §3.5): a SwiftUI header bar over the custom AppKit
/// `TimelineView`. The visible range and snapping toggle live in `TimelineViewport`, which
/// both halves share.
struct TimelinePane: View {
    let session: EditorSession
    @State private var viewport = TimelineViewport()

    var body: some View {
        VStack(spacing: 0) {
            TimelineHeaderBar(session: session, viewport: viewport)
            TimelineBody(session: session, viewport: viewport)
        }
        .background(Color(Theme.contentBackground))
    }
}

/// Hosts the AppKit `TimelineView` in SwiftUI. The view watches the session itself (see
/// `TimelineView.startObserving`), so `updateNSView` has nothing to do: that keeps SwiftUI
/// out of the per-frame playhead updates.
private struct TimelineBody: NSViewRepresentable {
    let session: EditorSession
    let viewport: TimelineViewport

    func makeNSView(context: Context) -> TimelineView {
        TimelineView(session: session, viewport: viewport)
    }

    func updateNSView(_ view: TimelineView, context: Context) {}
}
