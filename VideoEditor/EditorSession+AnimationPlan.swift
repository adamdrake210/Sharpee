import AppKit
import EditorCore

/// The animation plan being put together (ANIM-005): what the user asked for, the rows the AI
/// suggested (and the user changed), and whether a suggestion is on its way.
struct AnimationPlanDraft {
    var guidance = ""
    var entries: [AnimationPlan.Entry] = []
    var planning = false
    /// What the last suggestion cost (USD; 0 with OpenAI).
    var cost: Double?
    var error: String?
}

/// Plan Animations (ANIM-005): the AI reads the whole transcript and the markers still to do,
/// and suggests animations (where, how placed, what they show). The user checks the list in
/// the Plan Animations sheet, then has the ticked ones made several at a time in the
/// background, each its own undo step; a row from a marker marks it done.
extension EditorSession {
    /// How many animations a plan makes at the same time.
    static let planAtOnce = 3

    /// Insert ▸ Plan Animations…: shows the sheet (with the plan so far, if there is one).
    func openAnimationPlan() {
        if animationPlan == nil { animationPlan = AnimationPlanDraft() }
        animationPlanShown = true
    }

    /// The spoken words of the open video, on its timeline.
    var planWords: [AnimationPlan.TimedWord] {
        resolved.keptWords.compactMap { id in
            guard let t = resolved.wordTimes[id], let word = project.word(id)?.word else { return nil }
            return AnimationPlan.TimedWord(id: id, text: word.text, start: t.start, end: t.end)
        }
    }

    /// The brief for a plan of the open video.
    func animationPlanBrief(guidance: String) -> AnimationPlan.Brief {
        AnimationPlan.Brief(words: planWords,
                            markers: placedMarkers.filter { $0.marker.status == .todo }
                                .map { AnimationPlan.PlanMarker(id: $0.marker.id, time: $0.time, note: $0.marker.note) },
                            guidance: guidance, style: animationStyle, duration: resolved.duration,
                            vertical: video.canvas.isVertical)
    }

    /// "about $0.04" for asking for a plan, or nil with OpenAI.
    var animationPlanCostEstimate: String? {
        guard AIProvider.chosen == .anthropic else { return nil }
        let cost = AnimationPlan.cost(of: animationPlanBrief(guidance: animationPlan?.guidance ?? ""), price: AssistantClient.chosen.price)
        return String(format: "about $%.2f", max(0.01, cost))
    }

    /// Asks the AI for a plan and returns its rows, snapped to the words (not yet shown: see
    /// `suggestAnimationPlan`). Uses the main model (planning reads a lot and writes little).
    func askForAnimationPlan(guidance: String) async throws -> (entries: [AnimationPlan.Entry], cost: Double) {
        guard hasWords else { throw PlanFailure.noWords }
        var endpoint: URL?
        #if DEBUG
        endpoint = animationEndpoint
        #endif
        guard let key = AssistantClient.testURL != nil || endpoint != nil ? "test" : APIKeyStore.key else { throw AnimationFailure.noKey }
        let brief = animationPlanBrief(guidance: guidance)
        let provider = AIProvider.chosen
        let body = ([
            "model": AssistantClient.model(for: provider),
            "max_tokens": 16000,
            "system": brief.system,
            "output_config": ["effort": "medium", "format": ["type": "json_schema", "schema": AnimationPlan.schema(placements: brief.placements)]],
            "messages": [["role": "user", "content": brief.user]],
        ] as [String: Any]).merging(AssistantClient.fallbackFields(for: provider)) { a, _ in a }
        let data = try await pausingAgent {
            try await AssistantClient(apiKey: key, provider: provider, endpoint: endpoint)
                .send(try JSONSerialization.data(withJSONObject: body), beta: AssistantClient.fallbackBeta(for: provider), timeout: 300)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw PlanFailure.badReply }
        if json["stop_reason"] as? String == "refusal" { throw PlanFailure.badReply }
        let cost = AssistantClient.cost(json["usage"] as? [String: Any], provider: provider)
        assistant.addCost(cost)
        let content = json["content"] as? [[String: Any]] ?? []
        guard let text = content.first(where: { $0["type"] as? String == "text" })?["text"] as? String,
              let entries = AnimationPlan.parse(text, brief: brief) else { throw PlanFailure.badReply }
        return (AnimationPlan.snap(entries, to: brief.words), cost)
    }

    /// The sheet's Suggest: asks for a plan in the background and shows it (replacing the rows).
    func suggestAnimationPlan() {
        if animationPlan == nil { animationPlan = AnimationPlanDraft() }
        guard animationPlan?.planning == false else { return }
        let guidance = animationPlan?.guidance ?? ""
        animationPlan?.planning = true
        animationPlan?.error = nil
        startJob { [weak self] in
            guard let self else { return }
            do {
                let plan = try await self.askForAnimationPlan(guidance: guidance)
                self.animationPlan?.entries = plan.entries
                self.animationPlan?.cost = plan.cost
                if plan.entries.isEmpty { self.animationPlan?.error = "The AI didn't suggest any animations. Say what you'd like and try again." }
            } catch is CancellationError {
            } catch {
                self.animationPlan?.error = error.localizedDescription
            }
            self.animationPlan?.planning = false
        }
    }

    /// The ticked rows to make.
    var plannedToMake: [AnimationPlan.Entry] {
        (animationPlan?.entries ?? []).filter { $0.include && !$0.request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// The sheet's Make: makes the ticked rows, `planAtOnce` at a time, in the background; each
    /// lands on the Animations layer as its own undo step. The plan is cleared (its rows are
    /// being made). Returns the job.
    @discardableResult
    func makePlannedAnimations(style: AnimationStyle? = nil) -> Task<Void, Never>? {
        let rows = plannedToMake
        guard !rows.isEmpty else { return nil }
        let style = style ?? animationStyle
        animationPlan = nil
        animationPlanShown = false
        let queue = PlanQueue(rows)
        return startJob { [weak self] in
            guard let self else { return }
            // A few workers on the main actor, each taking the next row when it's done (the
            // waits for the AI and the rendering overlap).
            let workers: [Task<Void, Never>] = (0..<min(Self.planAtOnce, rows.count)).map { _ in
                Task { @MainActor in
                    while let row = queue.next() {
                        if Task.isCancelled { return }
                        do {
                            guard let range = self.plannedRange(row) else { throw PlanFailure.wordsGone }
                            _ = try await self.makeAnimation(request: row.request, range: range, placement: row.placement, style: style,
                                                             stock: row.stock.isEmpty ? nil : row.stock, marker: row.marker, select: false)
                        } catch is CancellationError {
                            return
                        } catch {
                            queue.failed.append("\"\(row.request.prefix(40))\": \(error.localizedDescription)")
                        }
                    }
                }
            }
            await withTaskCancellationHandler {
                for worker in workers { await worker.value }
            } onCancel: {
                for worker in workers { worker.cancel() }
            }
            if !queue.failed.isEmpty {
                self.lastError = "\(queue.failed.count) of the \(rows.count) planned animations couldn't be made. " + queue.failed.joined(separator: " ")
            }
        }
    }

    /// Where a row is now: from its first word's start to its last word's end (it moves with
    /// edits made since the plan), or nil if those words were cut.
    func plannedRange(_ row: AnimationPlan.Entry) -> TimeRange? {
        guard let from = row.from, let to = row.to else { return TimeRange(row.start, row.end) }
        guard let a = resolved.wordTimes[from], let b = resolved.wordTimes[to], b.end > a.start else { return nil }
        return TimeRange(a.start, b.end)
    }

    enum PlanFailure: LocalizedError {
        case noWords, badReply, wordsGone
        var errorDescription: String? {
            switch self {
            case .noWords: "There's no transcript to plan from yet."
            case .badReply: "The AI's plan couldn't be read. Try again."
            case .wordsGone: "its words have been cut since the plan was made."
            }
        }
    }
}

/// The rows still to make, handed out one at a time to the workers (all on the main actor).
@MainActor
private final class PlanQueue {
    private var rows: [AnimationPlan.Entry]
    var failed: [String] = []
    init(_ rows: [AnimationPlan.Entry]) { self.rows = rows }
    func next() -> AnimationPlan.Entry? { rows.isEmpty ? nil : rows.removeFirst() }
}
