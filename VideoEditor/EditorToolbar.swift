import SwiftUI
import EditorCore

struct EditorToolbar: ToolbarContent {
    @Bindable var session: EditorSession
    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { session.libraryVisible.toggle() } label: { Image(systemName: "sidebar.left") }
        }
    }
}
