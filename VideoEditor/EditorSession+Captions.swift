import Foundation
import EditorCore

/// Caption styles shared by every project (CAP-004: design a style once, reuse it by default).
/// Built-in styles plus Adam's saved ones, and which style new captions and new translated
/// subtitles get. Stored in the app's preferences as JSON.
@MainActor
enum CaptionLibrary {
    private static let savedKey = "CaptionStyles"
    private static let defaultKey = "CaptionDefaultStyle"
    private static let subtitleKey = "CaptionDefaultSubtitleStyle"

    /// Saved styles (newest last). A saved style with a built-in name replaces the built-in one.
    static var saved: [CaptionStyle] {
        get {
            guard let data = UserDefaults.standard.data(forKey: savedKey) else { return [] }
            return (try? JSONDecoder().decode([CaptionStyle].self, from: data)) ?? []
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: savedKey) }
    }

    /// Every style to choose from: built-ins first, then saved ones.
    static var all: [CaptionStyle] {
        let saved = saved
        let builtIn = CaptionStyle.builtIn.map { b in saved.first { $0.name == b.name } ?? b }
        return builtIn + saved.filter { s in !CaptionStyle.builtIn.contains { $0.name == s.name } }
    }

    static func style(named name: String?) -> CaptionStyle? { all.first { $0.name == name } }

    /// Saves (or replaces) a style by name.
    static func save(_ style: CaptionStyle) {
        var list = saved
        list.removeAll { $0.name == style.name }
        list.append(style)
        saved = list
    }

    static func delete(_ name: String) { saved.removeAll { $0.name == name } }

    /// Shorts have their own defaults: big word-by-word captions ("Bold pop") and phone-sized
    /// subtitles ("Shorts subtitle").
    private static let shortKey = "CaptionDefaultShortStyle"
    private static let shortSubtitleKey = "CaptionDefaultShortSubtitleStyle"

    private static func key(translated: Bool, short: Bool) -> String {
        switch (translated, short) {
        case (false, false): defaultKey
        case (true, false): subtitleKey
        case (false, true): shortKey
        case (true, true): shortSubtitleKey
        }
    }

    /// The style new captions (as spoken) or translated subtitles get, in a long-form video or a Short.
    static func defaultStyle(translated: Bool, short: Bool) -> CaptionStyle {
        let fallback: CaptionStyle = switch (translated, short) {
        case (false, false): .clean
        case (true, false): .subtitle
        case (false, true): .bold
        case (true, true): .shortsSubtitle
        }
        return style(named: UserDefaults.standard.string(forKey: key(translated: translated, short: short))) ?? fallback
    }

    static func setDefault(_ name: String, translated: Bool, short: Bool) {
        UserDefaults.standard.set(name, forKey: key(translated: translated, short: short))
    }

    static func isDefault(_ name: String, translated: Bool, short: Bool) -> Bool {
        defaultStyle(translated: translated, short: short).name == name
    }

    /// The style new captions get (as spoken) and new translated subtitles get.
    static func defaultStyle(translated: Bool) -> CaptionStyle {
        let name = UserDefaults.standard.string(forKey: translated ? subtitleKey : defaultKey)
        return style(named: name) ?? (translated ? .subtitle : .clean)
    }

    static func setDefault(_ name: String, translated: Bool) {
        UserDefaults.standard.set(name, forKey: translated ? subtitleKey : defaultKey)
    }

    static func isDefault(_ name: String, translated: Bool) -> Bool {
        defaultStyle(translated: translated).name == name
    }
}

extension EditorSession {
    /// The selected words in play order, or nil.
    var selectedWordRange: (from: WordID, through: WordID)? {
        guard case .words(let a, let b) = selection,
              let i = resolved.keptWords.firstIndex(of: a), let j = resolved.keptWords.firstIndex(of: b) else { return nil }
        return (resolved.keptWords[min(i, j)], resolved.keptWords[max(i, j)])
    }

    /// Words are selected that captions can be made from: the scenes' own words, or a
    /// voiceover's when the transcript shows one.
    var canAddCaptions: Bool { transcriptLayer != nil ? selectedLayerTimeRange != nil : selectedWordRange != nil }
    var hasWords: Bool { !captionableWords.isEmpty }

    /// Where every word the transcript shows plays (the voiceover's, or the scenes' own).
    private var captionableWords: [TimeRange] {
        if let layer = transcriptLayer { return resolved.layerWords(layer.id, project: project).map(\.time) }
        return resolved.keptWords.compactMap { resolved.wordTimes[$0] }
    }

    /// C: captions over the selected words, in the default style (QUICK-004). With
    /// `translateTo`, subtitles in that language instead (CAP-005), translated straight away.
    func addCaptionsToSelection(translateTo: Language? = nil) {
        let label = translateTo == nil ? "Add captions" : "Add \(translateTo!.name) subtitles"
        if transcriptLayer != nil {
            guard let range = selectedLayerTimeRange else { return }
            addCaptions(over: range, translateTo: translateTo, label: label)
        } else {
            guard let (from, through) = selectedWordRange else { return }
            addCaptions(from: from, through: through, translateTo: translateTo, label: label)
        }
    }

    /// Captions (or translated subtitles) for every word of the video.
    func addCaptionsToWholeVideo(translateTo: Language? = nil) {
        let label = translateTo == nil ? "Caption whole video" : "\(translateTo!.name) subtitles for whole video"
        if transcriptLayer != nil {
            let words = captionableWords
            guard let start = words.map(\.start).min(), let end = words.map(\.end).max() else { return }
            addCaptions(over: TimeRange(start, end), translateTo: translateTo, label: label)
        } else {
            guard let first = resolved.keptWords.first, let last = resolved.keptWords.last else { return }
            addCaptions(from: first, through: last, translateTo: translateTo, label: label)
        }
    }

    /// Captions of the words heard between timeline times `range` (the AI's add_captions):
    /// the voiceover's words when the transcript shows one, otherwise the scenes' own.
    func addCaptions(between range: TimeRange, translateTo: Language?) -> Bool {
        let label = translateTo == nil ? "Add captions" : "Add \(translateTo!.name) subtitles"
        if transcriptLayer != nil {
            let words = captionableWords.filter { $0.end > range.start && $0.start < range.end }
            guard let start = words.map(\.start).min(), let end = words.map(\.end).max() else { return false }
            addCaptions(over: TimeRange(start, end), translateTo: translateTo, label: label)
        } else {
            let r = resolved
            let words = r.keptWords.filter { id in r.wordTimes[id].map { $0.end > range.start && $0.start < range.end } ?? false }
            guard let a = words.first, let b = words.last else { return false }
            addCaptions(from: a, through: b, translateTo: translateTo, label: label)
        }
        return true
    }

    private func newCaptions(translateTo: Language?) -> Captions {
        Captions(style: CaptionLibrary.defaultStyle(translated: translateTo != nil, short: video.kind == .short),
                 translateTo: translateTo)
    }

    private func addCaptions(from: WordID, through: WordID, translateTo: Language?, label: String) {
        addCaptions(.addCaptions(videoID, from: from, through: through, newCaptions(translateTo: translateTo)),
                    translateTo: translateTo, label: label)
    }

    /// Captions of the voiceover's words over a stretch of the timeline.
    private func addCaptions(over range: TimeRange, translateTo: Language?, label: String) {
        guard let layer = transcriptLayer else { return }
        var captions = newCaptions(translateTo: translateTo)
        captions.layer = layer.id
        addCaptions(.addLayerCaptions(videoID, range, captions), translateTo: translateTo, label: label)
    }

    private func addCaptions(_ op: EditOperation, translateTo: Language?, label: String) {
        let before = Set(video.layers.flatMap(\.items).map(\.id))
        perform(op, label: label)
        // Select the new item, so the inspector shows its settings.
        if let item = video.layers.flatMap(\.items).first(where: { !before.contains($0.id) }) {
            selection = .item(item.id)
            if translateTo != nil { translate(item.id) }
        }
    }

    /// Changes a captions item's settings as one undoable edit.
    func updateCaptions(_ id: ItemID, label: String, _ change: (inout Captions, inout Item) -> Void) {
        guard var item = video.item(id)?.item, case .captions(var c) = item.content else { return }
        change(&c, &item)
        item.content = .captions(c)
        updateItem(item, label: label)
    }
}

// MARK: - Translation (CAP-005, CAP-007)

extension EditorSession {
    /// Translates the sentences of a captions item that don't have a translation yet, in the
    /// background. The result is saved as one undoable edit ("Translate subtitles").
    func translate(_ id: ItemID) {
        guard translationTasks[id] == nil, let item = video.item(id)?.item,
              case .captions(let c) = item.content, let language = c.translateTo else { return }
        let sentences = CaptionCues.untranslated(item: item, captions: c, resolved: resolved, project: project)
        guard !sentences.isEmpty else { return }
        guard let key = APIKeyStore.key else { lastError = Translator.Failure.noKey.localizedDescription; return }

        translating[id] = 0
        // Progress arrives on a background thread; hop to the main thread to show it.
        let report: @Sendable (Double) -> Void = { [weak self] p in
            Task { @MainActor in if self?.translating[id] != nil { self?.translating[id] = p } }
        }
        let translator = Translator(apiKey: key)
        translationTasks[id] = Task { @MainActor [weak self] in
            do {
                let result = try await translator.translate(sentences, into: language, progress: report)
                // Merge into the item as it is now (it may have been edited meanwhile).
                self?.updateCaptions(id, label: "Translate subtitles") { c, _ in
                    c.translations.merge(result.translations) { _, new in new }
                }
                self?.lastTranslationCost = result.cost
            } catch is CancellationError {
            } catch {
                self?.lastError = error.localizedDescription
            }
            self?.translating[id] = nil
            self?.translationTasks[id] = nil
        }
    }

    func cancelTranslation(_ id: ItemID) { translationTasks[id]?.cancel() }

    /// Sentences of an item still waiting for a translation.
    func untranslatedCount(_ item: Item) -> Int {
        guard case .captions(let c) = item.content else { return 0 }
        return CaptionCues.untranslated(item: item, captions: c, resolved: resolved, project: project).count
    }
}

// MARK: - Editing one subtitle by hand

extension EditorSession {
    /// Sets the translation of one sentence of a subtitles item to text typed by the user
    /// (empty: back to automatic, so Translate fills it in again). One undoable edit.
    func setTranslation(_ id: ItemID, spoken: String, to text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        updateCaptions(id, label: clean.isEmpty ? "Clear subtitle text" : "Edit subtitle text") { c, _ in
            c.translations[spoken] = clean.isEmpty ? nil : clean
        }
    }

    /// Asks Claude to translate one sentence again (e.g. it came back untranslated). A
    /// sentence heard as already in the target language is sent as the other language: that's
    /// a transcriber mistake if the user wants it translated.
    func translateAgain(_ id: ItemID, sentence: CaptionSentence) {
        guard translationTasks[id] == nil, let item = video.item(id)?.item,
              case .captions(let c) = item.content, let language = c.translateTo else { return }
        guard let key = APIKeyStore.key else { lastError = Translator.Failure.noKey.localizedDescription; return }
        var s = sentence
        if s.language == language { s.language = language == .en ? .cs : .en }
        translating[id] = 0
        let translator = Translator(apiKey: key)
        translationTasks[id] = Task { @MainActor [weak self] in
            do {
                let result = try await translator.translate([s], into: language) { _ in }
                if let text = result.translations[sentence.text] ?? result.translations.values.first {
                    self?.setTranslation(id, spoken: sentence.text, to: text)
                }
                self?.lastTranslationCost = result.cost
            } catch is CancellationError {
            } catch {
                self?.lastError = error.localizedDescription
            }
            self?.translating[id] = nil
            self?.translationTasks[id] = nil
        }
    }
}
