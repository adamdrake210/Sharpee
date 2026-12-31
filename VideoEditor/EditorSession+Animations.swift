import AppKit
import EditorCore

/// Words the Animate sheet is open for.
struct AnimateRequest: Identifiable {
    let id = UUID()
    let range: TimeRange
}

/// An animation being made, for the Jobs list.
struct AnimationJob: Hashable {
    var name: String
    var progress: Double
}

/// AI animations (ANIM-001): the AI writes a page in the user's style, the app turns it into a
/// video with a transparent background (`AnimationRenderer`), and it goes on the "Animations"
/// layer over the words it's about, anchored to them. Changing one asks the AI to edit its own
/// page; every change is one undo step, and earlier pages and videos stay in the project.
extension EditorSession {
    static let animationLayerName = "Animations"
    /// Frames a second animations are made at (the export resamples to the video's rate).
    static let animationFPS = 30
    /// What earlier animations cost (USD, newest last), for the estimate (ANIM-004).
    static let animationCostsKey = "AnimationCosts"

    /// The style this project's animations use: the project's own (ANIM-002), else the
    /// default from Settings.
    var animationStyle: AnimationStyle {
        let store = AnimationStyleStore.shared
        return project.animationStyle.flatMap { name in store.styles.first { $0.name == name } } ?? store.defaultStyle
    }

    /// Makes `style` this project's animation style (nil: back to the default from Settings).
    /// One undo step.
    func setProjectAnimationStyle(_ name: String?) {
        guard name != project.animationStyle else { return }
        perform(.setAnimationStyle(name), label: name == nil ? "Default animation style" : "Animation style: \(name!)")
    }

    /// Selection popup ▸ Animate: opens the Animate sheet for the selected words.
    func openAnimate() {
        guard let range = selectedWordsTime else { NSSound.beep(); return }
        animateRequest = AnimateRequest(range: range)
    }

    /// What the next animation will roughly cost, for the sheet and inspector ("about
    /// $0.17–0.42"), or nil with OpenAI (no prices known).
    func animationCostEstimate(count: Int = 1) -> String? {
        guard AIProvider.chosen == .anthropic else { return nil }
        let earlier = UserDefaults.app.array(forKey: Self.animationCostsKey) as? [Double] ?? []
        return AnimationCost.text(AnimationCost.estimate(price: AssistantClient.animationModel.price, earlier: earlier), count: count)
    }

    /// Makes an animation in the background (the Animate sheet); problems show as a message.
    func startAnimation(request: String, range: TimeRange, placement: AnimationPlacement, style: AnimationStyle,
                        versions: Int = 1, stock: String? = nil) {
        startJob { [weak self] in
            guard let self else { return }
            do { _ = try await self.makeAnimation(request: request, range: range, placement: placement, style: style,
                                                  versions: versions, stock: stock) }
            catch is CancellationError {}
            catch { self.lastError = error.localizedDescription }
        }
    }

    /// Makes an animation of `request` over the words in `range` (at most 20 s) and puts it on
    /// the Animations layer, selected. Returns the new item. Waits until it's done (the agent
    /// tool waits for it; the sheet runs it as a background job).
    /// `versions`: how many to make at once (1–3, AI-017), each taking a different approach;
    /// the first is shown and the inspector switches between them.
    /// `stock`: words to find stock pictures for (Pixabay), fetched first for the AI to use.
    @discardableResult
    /// `marker`: the marker it carries out (a plan's row), set to done in the same undo step.
    /// `select`: select it afterwards (not when a plan makes several).
    func makeAnimation(request: String, range: TimeRange, placement: AnimationPlacement, style: AnimationStyle,
                       versions: Int = 1, stock: String? = nil, marker: MarkerID? = nil, select: Bool = true) async throws -> ItemID {
        guard placement.fits(video.canvas) else { throw AnimationFailure.doesntFit }
        let span = animationSpan(range)
        let size = placement.pageSize(canvas: video.canvas)
        // The wait isn't the agent's (see `pausingAgent`); the edit afterwards is.
        var brief = AnimationBrief(request: request, style: style, placement: placement, width: size.width, height: size.height,
                           duration: span.duration, words: timedWords(in: TimeRange(span.time, span.time + span.duration)),
                           images: projectImagePaths())
        let stockWords = stock?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !stockWords.isEmpty {
            guard let packageURL else { throw AnimationFailure.noProject }
            brief.stock = try await pausingAgent {
                try await StockPictures.fetch(stockWords, portrait: video.canvas.isVertical, package: packageURL)
            }
        }
        let count = max(1, min(3, versions))
        // Several at once: the AI writes them side by side (the waits overlap, each its own
        // task on the main actor); one that fails doesn't stop the others.
        let tasks: [Task<MadeAnimation, Error>] = (1...count).map { n in
            var numbered = brief
            if count > 1 { numbered.version = (n, count) }
            let one = numbered
            let name = count > 1 ? "\(request) (\(n) of \(count))" : request
            return Task { @MainActor in try await self.produceAnimation(one, jobName: name) }
        }
        let results: [Result<MadeAnimation, Error>] = await pausingAgent {
            await withTaskCancellationHandler {
                var all: [Result<MadeAnimation, Error>] = []
                for task in tasks { all.append(await task.result) }
                return all
            } onCancel: {
                for task in tasks { task.cancel() }
            }
        }
        let madeAll = results.compactMap { try? $0.get() }
        guard let made = madeAll.first else {
            if case .failure(let error)? = results.first { throw error }
            throw CancellationError()
        }
        if madeAll.count < count {
            lastError = "\(count - madeAll.count) of the \(count) versions couldn't be made; the others are in the inspector."
        }

        var item = Item(start: span.start, end: span.end, content: .media(made.source.id, speechLocked: false),
                        transform: placement.transform)
        item.animation = AnimationInfo(request: request, style: style.name, placement: placement, page: made.page,
                                       cost: madeAll.reduce(0) { $0 + $1.cost },
                                       versions: madeAll.count > 1 ? madeAll.map { .init(page: $0.page, source: $0.source.id, name: $0.name) } : nil,
                                       stock: brief.stock.isEmpty ? nil : brief.stock)
        var ops: [EditOperation] = madeAll.map { .addSource($0.source) }
        let busy = TimeRange(span.time, span.time + span.duration)
        if let layer = video.layers.last(where: { $0.name == Self.animationLayerName && $0.kind == .video
            && !$0.items.contains { resolved.itemTimes[$0.id]?.overlaps(busy) ?? false } }) {
            ops.append(.insertItem(videoID, layer.id, item))
        } else {
            let layer = Layer(name: Self.animationLayerName, kind: .video)
            ops += [.addLayer(videoID, layer), .insertItem(videoID, layer.id, item)]
        }
        if let marker, var m = video.marker(marker) {
            m.status = .done
            m.reply = "Animation: \(made.name)"
            ops.append(.updateMarker(videoID, m))
        }
        perform(ops, label: "Animation: \(made.name)")
        if select, video.item(item.id) != nil { self.select(items: [item.id]) }
        return item.id
    }

    /// Inspector ▸ Change it… (`change`), or Regenerate (no change: a fresh attempt), or a new
    /// placement or style (made again for it). The item keeps its place; its picture is
    /// replaced in one undo step.
    @discardableResult
    /// `in`: another video of the project than the open one (a new Short's animations are
    /// fitted to it in the background, `fitAnimations`).
    func remakeAnimation(_ itemID: ItemID, change: String? = nil, placement: AnimationPlacement? = nil,
                         style: AnimationStyle? = nil, in otherVideo: VideoID? = nil, label wanted: String? = nil) async throws -> ItemID {
        let targetID = otherVideo ?? videoID
        guard let target = project.video(targetID) else { throw AnimationFailure.notAnAnimation }
        let timing = targetID == videoID ? resolved : ResolvedVideo(project: project, video: target)
        guard let item = target.item(itemID)?.item, let info = item.animation, let times = timing.itemTimes[itemID] else {
            throw AnimationFailure.notAnAnimation
        }
        let style = style ?? AnimationStyleStore.shared.styles.first(where: { $0.name == info.style }) ?? animationStyle
        let placement = placement ?? info.placement
        guard placement.fits(target.canvas) else { throw AnimationFailure.doesntFit }
        let size = placement.pageSize(canvas: target.canvas)
        let duration = min(times.end - times.start, AnimationBrief.maxDuration)
        // A change edits the page as it is; anything else starts from the request again.
        let previous = change == nil ? nil : packageURL.flatMap { try? String(contentsOf: $0.appending(path: info.page), encoding: .utf8) }
        var brief = AnimationBrief(request: info.request, style: style, placement: placement,
                                   width: size.width, height: size.height, duration: duration,
                                   words: timedWords(in: times, of: timing), images: projectImagePaths(),
                                   previousPage: previous, change: previous == nil ? nil : change)
        brief.stock = info.stock ?? []
        let made = try await pausingAgent { try await produceAnimation(brief, jobName: wanted ?? change ?? info.request) }
        // It may have been deleted while it was being made.
        guard var current = project.video(targetID)?.item(itemID)?.item else { return itemID }
        current.content = .media(made.source.id, speechLocked: false)
        // With versions, the new page takes the place of the one that was showing.
        var versions = info.versions
        if let i = info.currentVersion { versions?[i] = .init(page: made.page, source: made.source.id, name: made.name) }
        current.animation = AnimationInfo(request: info.request, style: style.name, placement: placement, page: made.page,
                                          cost: made.cost, versions: versions, stock: info.stock)
        // A new placement puts it where that placement goes (otherwise it stays where it was moved).
        if placement != info.placement { current.transform = placement.transform }
        let label = wanted ?? (change != nil ? "Change animation" : placement != info.placement ? "Animation placement"
            : style.name != info.style ? "Animation style" : "Regenerate animation")
        perform([.addSource(made.source), .updateItem(targetID, current)], label: label)
        return itemID
    }

    /// Inspector ▸ Version: shows another of the versions made (`index` from 0). One undo step;
    /// nothing is made, so it's free.
    func useAnimationVersion(_ itemID: ItemID, _ index: Int) {
        guard var item = video.item(itemID)?.item, var info = item.animation, let versions = info.versions,
              versions.indices.contains(index), info.currentVersion != index else { return }
        item.content = .media(versions[index].source, speechLocked: false)
        info.page = versions[index].page
        item.animation = info
        perform(.updateItem(videoID, item), label: "Animation version \(index + 1)")
    }

    /// A new Short (or any video of another shape) brought animations made for the long video:
    /// each is made again for its frame in the background, from its own page ("make it fit"),
    /// side by side becoming stacked. One at a time, each its own undo step. Returns the job.
    @discardableResult
    func fitAnimations(in targetID: VideoID) -> Task<Void, Never>? {
        guard let target = project.video(targetID) else { return nil }
        let items = target.layers.flatMap(\.items).filter { item in
            guard let info = item.animation, case .media(let id, _) = item.content, let source = project.source(id) else { return false }
            // Made for another shape of frame (its clip isn't the shape this placement needs here).
            let size = info.placement.fitted(to: target.canvas).pageSize(canvas: target.canvas)
            return abs(Double(source.pixelWidth) / Double(max(1, source.pixelHeight)) - Double(size.width) / Double(size.height)) > 0.02
        }
        guard !items.isEmpty else { return nil }
        let canvas = target.canvas
        return startJob { [weak self] in
            for item in items {
                guard let self, let info = item.animation else { return }
                let placement = info.placement.fitted(to: canvas)
                let note = "This animation is now in a \(canvas.isVertical ? "vertical Short" : "video") (\(placement.name.lowercased())). Rework the layout for the new size, keeping the same content, look and timing."
                do { _ = try await self.remakeAnimation(item.id, change: note, placement: placement, in: targetID, label: "Fit animation to \(target.name)") }
                catch is CancellationError { return }
                catch { self.lastError = "An animation couldn't be fitted to \(target.name): \(error.localizedDescription)"; return }
            }
        }
    }

    enum AnimationFailure: LocalizedError {
        case noProject, noKey, notAnAnimation, doesntFit, problems([String])
        var errorDescription: String? {
            switch self {
            case .noProject: "Open or create a project first."
            case .noKey: "Add your \(AIProvider.chosen.name) API key in Settings (⌘,) ▸ API Keys to make animations."
            case .notAnAnimation: "That isn't an AI animation."
            case .doesntFit: "Side by side is for landscape videos and stacked for Shorts."
            case .problems(let list): "The animation didn't come out right: " + list.joined(separator: " ")
            }
        }
    }

    // MARK: Making one

    private struct MadeAnimation { var name: String; var page: String; var source: SourceMedia; var cost: Double }

    /// Asks the AI for the page, checks it, renders it into the project's animations folder,
    /// and gives one more try (with what was wrong) if the checks fail. Shows a job meanwhile.
    private func produceAnimation(_ brief: AnimationBrief, jobName: String) async throws -> MadeAnimation {
        guard let packageURL else { throw AnimationFailure.noProject }
        var endpoint: URL?
        #if DEBUG
        endpoint = animationEndpoint
        #endif
        guard let key = AssistantClient.testURL != nil || endpoint != nil ? "test" : APIKeyStore.key else { throw AnimationFailure.noKey }
        let jobID = UUID()
        let title = "Animation · " + String(jobName.prefix(40))
        makingAnimations[jobID] = AnimationJob(name: title, progress: 0.05)
        defer { makingAnimations[jobID] = nil }
        let folder = packageURL.appending(path: "animations")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let writer = AnimationWriter(apiKey: key, endpoint: endpoint)
        var brief = brief
        var cost = 0.0
        var triedAgain = false
        while true {
            try Task.checkCancellation()
            let page = try await writer.write(brief)
            cost += page.cost
            assistant.addCost(page.cost)
            makingAnimations[jobID]?.progress = 0.4
            // Checks that need no rendering first, then the ones found while playing it.
            var problems = AnimationBrief.problems(in: page.html)
            var result: MadeAnimation?
            if problems.isEmpty {
                let htmlURL = Self.unusedPair(in: folder, name: page.name)
                let movieURL = htmlURL.deletingPathExtension().appendingPathExtension("mov")
                try page.html.write(to: htmlURL, atomically: true, encoding: .utf8)
                let report = try await AnimationRenderer().render(
                    page: htmlURL, readAccess: packageURL, to: movieURL,
                    width: brief.width, height: brief.height, fps: Self.animationFPS, duration: brief.duration) { [weak self] p in
                        self?.makingAnimations[jobID]?.progress = 0.4 + 0.6 * p
                    }
                problems = report.problems
                if FileManager.default.fileExists(atPath: movieURL.path) {
                    var source = try await MediaFiles.probe(movieURL)
                    source.kind = .clip
                    source.name = page.name
                    source.location = .collected(relativePath: "animations/" + movieURL.lastPathComponent)
                    result = MadeAnimation(name: page.name, page: "animations/" + htmlURL.lastPathComponent, source: source, cost: cost)
                }
            }
            if problems.isEmpty, let result {
                Self.rememberAnimationCost(cost)
                return result
            }
            // One more try, telling the AI what was wrong; then keep what there is, if anything.
            if !triedAgain {
                triedAgain = true
                // The fix starts from the page just written (a change is already in it).
                brief.problems = problems
                brief.previousPage = page.html
                brief.change = nil
                makingAnimations[jobID]?.progress = 0.05
                continue
            }
            if var result {
                result.cost = cost
                Self.rememberAnimationCost(cost)
                lastError = "The animation may not look right: " + problems.joined(separator: " ") + " Use Change it… in the inspector to fix it."
                return result
            }
            throw AnimationFailure.problems(problems)
        }
    }

    /// Where the animation starts and ends: the first selected word's start to the last one's
    /// end (anchored to them, so it moves with the speech), at most 20 s.
    private func animationSpan(_ range: TimeRange) -> (start: Anchor, end: Anchor, time: Double, duration: Double) {
        let ids = resolved.keptWords.filter { id in
            guard let t = resolved.wordTimes[id] else { return false }
            return t.end > range.start + 0.01 && t.start < range.end - 0.01
        }
        let length = min(range.end - range.start, AnimationBrief.maxDuration)
        if let first = ids.first, let last = ids.last, let t0 = resolved.wordTimes[first], let t1 = resolved.wordTimes[last],
           t1.end - t0.start <= AnimationBrief.maxDuration + 0.01 {
            return (.word(first, edge: .start, offset: 0), .word(last, edge: .end, offset: 0), t0.start, t1.end - t0.start)
        }
        let start = resolved.anchor(at: range.start)
        return (start, start.shifted(by: length), range.start, length)
    }

    /// The words spoken in `range`, timed from its start (for beats on words).
    private func timedWords(in range: TimeRange, of timing: ResolvedVideo? = nil) -> [AnimationBrief.TimedWord] {
        let resolved = timing ?? self.resolved
        return resolved.keptWords.compactMap { id in
            guard let t = resolved.wordTimes[id], t.start >= range.start - 0.01, t.start < range.end,
                  let word = project.word(id)?.word else { return nil }
            return AnimationBrief.TimedWord(text: word.text, time: max(0, t.start - range.start))
        }
    }

    /// The project's own pictures, by their path from an animation page ("../media/logo.png").
    private func projectImagePaths() -> [String] {
        project.sources.compactMap { source in
            guard source.kind == .image, case .collected(let relative) = source.location else { return nil }
            return "../" + relative
        }
    }

    /// "<name>.html" in the folder, numbered if it or its video is taken.
    private static func unusedPair(in folder: URL, name: String) -> URL {
        let clean = String(name.map { "/:\\".contains($0) ? "-" : $0 }).trimmingCharacters(in: .whitespaces)
        var n = 1
        while true {
            let base = n == 1 ? clean : "\(clean) \(n)"
            let html = folder.appending(path: base + ".html")
            let mov = folder.appending(path: base + ".mov")
            if !FileManager.default.fileExists(atPath: html.path), !FileManager.default.fileExists(atPath: mov.path) { return html }
            n += 1
        }
    }

    private static func rememberAnimationCost(_ cost: Double) {
        guard cost > 0 else { return }
        let earlier = UserDefaults.app.array(forKey: animationCostsKey) as? [Double] ?? []
        UserDefaults.app.set(Array((earlier + [cost]).suffix(10)), forKey: animationCostsKey)
    }
}
