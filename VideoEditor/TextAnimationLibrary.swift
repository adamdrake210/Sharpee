import Foundation
import EditorCore

/// Text animation templates (LIB-009, CAP-008) for every project, like `TitleLibrary`:
/// the built-in ones plus the user's saved ones, stored in the app's preferences as JSON.
/// The one new titles get is the last In/Out used (`EditorSession.lastTitleAnimation`).
enum TextAnimationLibrary {
    private static let savedKey = "TextAnimationTemplates"

    /// Saved templates (in the order saved). A saved one with a built-in name replaces it.
    static var saved: [TextAnimationTemplate] {
        get {
            guard let data = UserDefaults.app.data(forKey: savedKey) else { return [] }
            return (try? JSONDecoder().decode([TextAnimationTemplate].self, from: data)) ?? []
        }
        set { UserDefaults.app.set(try? JSONEncoder().encode(newValue), forKey: savedKey) }
    }

    /// Every template to choose from: built-ins first, then saved ones.
    static var all: [TextAnimationTemplate] {
        let saved = saved
        let builtIn = TextAnimationTemplate.builtIn.map { b in saved.first { $0.name == b.name } ?? b }
        return builtIn + saved.filter { s in TextAnimationTemplate.builtIn(named: s.name) == nil }
    }

    static func template(named name: String?) -> TextAnimationTemplate? {
        guard let name else { return nil }
        return all.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// The template a title's In and Out match, if any.
    static func template(in a: TextAnimation?, out b: TextAnimation?) -> TextAnimationTemplate? {
        all.first { $0.matches(in: a, out: b) }
    }

    static func isSaved(_ name: String) -> Bool { saved.contains { $0.name == name } }

    /// Saves (or replaces) a template by name.
    static func save(_ template: TextAnimationTemplate) {
        var list = saved
        if let i = list.firstIndex(where: { $0.name == template.name }) { list[i] = template } else { list.append(template) }
        saved = list
    }

    static func delete(_ name: String) { saved.removeAll { $0.name == name } }

    /// Whether new titles get this one.
    static func isDefault(_ template: TextAnimationTemplate) -> Bool {
        let last = EditorSession.lastTitleAnimation
        return template.matches(in: last.in, out: last.out)
    }
}
