import EditorCore
import SwiftUI

/// Settings ▸ General ▸ Languages you speak: a row per language with a − button, and a menu
/// to add another (`SpokenLanguages`).
struct SpokenLanguagesEditor: View {
    @AppStorage(SpokenLanguages.key, store: .app) private var codes = ""

    private var languages: [Language] { SpokenLanguages.parse(codes) ?? SpokenLanguages.fromMac }

    var body: some View {
        ForEach(languages, id: \.self) { language in
            HStack {
                Text(language.name)
                Text(language.tag).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Button {
                    save(languages.filter { $0 != language })
                } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .disabled(languages.count == 1)          // at least one
                .help("Remove \(language.name)")
            }
        }
        Menu("Add a Language") {
            ForEach(Language.all.filter { !languages.contains($0) }, id: \.self) { language in
                Button(language.name) { save(languages + [language]) }
            }
        }
        .fixedSize()
    }

    private func save(_ list: [Language]) { codes = list.map(\.rawValue).joined(separator: ",") }
}
