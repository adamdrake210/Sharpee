import SwiftUI
import EditorCore

struct LibrarySidebar: View {
    let session: EditorSession
    var body: some View { Text("Library").frame(maxWidth: .infinity, maxHeight: .infinity) }
}
