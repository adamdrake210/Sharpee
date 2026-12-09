import Foundation
import EditorCore

/// Using caption styles and text animation templates from the library (LIB-009): click one
/// in the sidebar (or the AI names one) and it goes onto what's selected.
extension EditorSession {
    /// The selected items that are titles / captions.
    var selectedTitles: [Item] { selectedItems.filter { $0.titleLook != nil } }
    var selectedCaptions: [Item] {
        selectedItems.filter { if case .captions = $0.content { true } else { false } }
    }

    private var selectedItems: [Item] {
        selectedItemIDs.compactMap { video.item($0)?.item }
    }

    /// A text animation template: onto the selected titles (one undo step), and new titles get
    /// it from now on. Returns how many titles changed.
    @discardableResult
    func useAnimation(_ template: TextAnimationTemplate) -> Int {
        EditorSession.lastTitleAnimation = (template.animateIn, template.animateOut)
        libraryVersion += 1
        let changed = selectedTitles.filter { !template.matches(in: $0.animateIn, out: $0.animateOut) }.map { title in
            var t = title
            t.animateIn = template.animateIn
            t.animateOut = template.animateOut
            return t
        }
        if !changed.isEmpty {
            perform(changed.map { .updateItem(videoID, $0) }, label: "Animation: \(template.name)")
        }
        return changed.count
    }

    /// Saves a title's In and Out as a template ("Pop in · Fade out" unless named).
    @discardableResult
    func saveAnimation(of title: Item, name: String? = nil) -> TextAnimationTemplate {
        let template = TextAnimationTemplate(name: name ?? TextAnimationTemplate.describe(in: title.animateIn, out: title.animateOut),
                                             in: title.animateIn, out: title.animateOut)
        TextAnimationLibrary.save(template)
        libraryVersion += 1
        return template
    }

    /// Whether a caption style has somewhere to go: selected captions, or selected words.
    var canUseCaptionStyle: Bool { !selectedCaptions.isEmpty || canAddCaptions }

    /// A caption style: onto the selected captions (one undo step), or captions on the selected
    /// words in this style.
    func useCaptionStyle(_ style: CaptionStyle) {
        let captions = selectedCaptions
        if captions.isEmpty {
            addCaptionsToSelection(style: style)
            return
        }
        let changed = captions.compactMap { item -> Item? in
            guard case .captions(var c) = item.content, c.style != style else { return nil }
            c.style = style
            var i = item
            i.content = .captions(c)
            return i
        }
        if !changed.isEmpty {
            perform(changed.map { .updateItem(videoID, $0) }, label: "Caption style: \(style.name)")
        }
    }
}
