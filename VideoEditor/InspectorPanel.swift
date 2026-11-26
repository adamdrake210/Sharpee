import SwiftUI
import EditorCore

struct InspectorPanel: View {
    let session: EditorSession
    var body: some View { Text("Inspector").frame(maxWidth: .infinity, maxHeight: .infinity) }
}
