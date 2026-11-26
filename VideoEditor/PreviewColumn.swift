import SwiftUI
import EditorCore

struct PreviewColumn: View {
    let session: EditorSession
    var body: some View { Text("Preview").frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(Theme.viewerBackground)) }
}
