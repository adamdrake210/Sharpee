import Foundation
import Observation
import EditorCore

/// The command bar's assistant (⌘K, QUICK-008, AI-011): Claude (or an OpenAI model, as chosen in
/// Settings) carries out a typed instruction ("put the logo512 in the bottom right corner of the
/// whole video") with the same tools agents use over MCP (`AgentTools`), through the user's key.
///
/// It's a tool-use loop: send the instruction with the tools; when Claude asks for a tool,
/// run it in the app and send back the result; repeat until it's finished. Everything one
/// instruction changes is one undo step (AI-009), labelled "Claude" (or "OpenAI") in History.
@MainActor
@Observable
final class AssistantRun {
    /// What's happening now ("Adding logo512…"), while running.
    private(set) var status: String?
    /// Claude's answer when it's done (what it did, or why it couldn't).
    private(set) var reply: String?
    private(set) var error: String?
    /// What this instruction cost in USD (NFR-007).
    private(set) var cost: Double = 0
    /// The tools it used, in order (shown as small steps).
    private(set) var steps: [String] = []
    private(set) var isRunning = false
    /// The run's id: its edits are one undo step.
    private(set) var runID: UUID?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Enough rounds for a few dozen edits; a runaway loop stops here.
    static let maxRounds = 25
    /// A whole video edited with a skill (an editing template) takes more: reading, a hook, the
    /// intro, captions, B-roll, checking.
    static let maxRoundsForWholeVideo = 60

    /// Adds what a tool's own Claude call cost (add_broll looking at clips) to this run's cost.
    func addCost(_ usd: Double) { if isRunning { cost += usd } }

    func cancel() {
        task?.cancel()
        task = nil
        isRunning = false
        status = nil
    }

    /// Carries out `instruction` in `session`.
    /// `effort`: how hard Claude thinks ("low" for a quick command, "medium" for a batch of
    /// markers).
    func start(_ instruction: String, session: EditorSession, effort: String = "low", maxRounds: Int = AssistantRun.maxRounds) {
        cancel()
        reply = nil; error = nil; cost = 0; steps = []
        // Testing: `-AssistantURL http://127.0.0.1:…` sends requests to a stand-in server
        // instead (no key needed, nothing billed, no Keychain prompt).
        guard let key = AssistantClient.testURL != nil ? "test" : APIKeyStore.key else {
            error = "Add your \(AIProvider.chosen.name) API key in Settings (⌘,) ▸ API Keys to use the assistant."
            return
        }
        let run = UUID()
        runID = run
        isRunning = true
        status = "Thinking…"
        task = Task { [weak self] in
            await self?.loop(instruction, key: key, run: run, session: session, effort: effort, maxRounds: maxRounds)
            self?.isRunning = false
            self?.status = nil
        }
    }

    private func loop(_ instruction: String, key: String, run: UUID, session: EditorSession, effort: String,
                      maxRounds: Int) async {
        let client = AssistantClient(apiKey: key)
        let tools = AgentTools.tools.map { ["name": $0.name, "description": $0.description, "input_schema": $0.schema] }
        // The project as it is now goes with the instruction, so simple requests need no
        // extra round trip to look first.
        let overview = AgentTools.text(AgentTools.overview(session))
        var messages: [[String: Any]] = [[
            "role": "user",
            "content": "<project>\n\(overview)\n</project>\n\nInstruction: \(instruction)",
        ]]

        for _ in 0..<maxRounds {
            guard !Task.isCancelled else { return }
            let body: [String: Any] = [
                "model": AssistantClient.model,
                "max_tokens": 16000,
                "system": Self.system,
                "tools": tools,
                "messages": messages,
                // Short editing commands don't need deep thought; keeps replies quick.
                "output_config": ["effort": effort],
                // The instructions and tools are the same every round: cache them.
                "cache_control": ["type": "ephemeral"],
            ]
            let response: [String: Any]
            do {
                let data = try JSONSerialization.data(withJSONObject: body)
                let reply = try await client.send(data)
                guard let parsed = try JSONSerialization.jsonObject(with: reply) as? [String: Any] else {
                    throw AssistantClient.Failure.badReply
                }
                response = parsed
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
                return
            }
            addCost(response["usage"] as? [String: Any])

            let content = response["content"] as? [[String: Any]] ?? []
            // The assistant's turn goes back exactly as it came (thinking blocks included).
            messages.append(["role": "assistant", "content": content])
            let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { reply = text }

            let stop = response["stop_reason"] as? String
            guard stop == "tool_use" else {
                if stop == "refusal" { error = "The AI declined this request." }
                if stop == "max_tokens" { error = "The answer got too long and was cut off." }
                return
            }
            // Run each requested tool in the app and send the results back.
            var results: [[String: Any]] = []
            for block in content where block["type"] as? String == "tool_use" {
                guard let id = block["id"] as? String, let name = block["name"] as? String else { continue }
                let input = block["input"] as? [String: Any] ?? [:]
                let says = AgentTools.tool(name)?.status(input) ?? "Working…"
                status = says
                steps.append(says.replacingOccurrences(of: "…", with: ""))
                do {
                    let result = try await AgentTools.run(name, input, session: session, agent: AIProvider.chosen.editorName,
                                                          origin: .assistant(cost: nil), run: run)
                    results.append(["type": "tool_result", "tool_use_id": id, "content": AgentTools.text(result)])
                } catch let failure as AgentTools.Failure {
                    results.append(["type": "tool_result", "tool_use_id": id, "content": failure.message, "is_error": true])
                } catch {
                    results.append(["type": "tool_result", "tool_use_id": id, "content": error.localizedDescription, "is_error": true])
                }
            }
            messages.append(["role": "user", "content": results])
            status = "Thinking…"
        }
        error = "Stopped after \(maxRounds) rounds without finishing."
    }

    private func addCost(_ usage: [String: Any]?) {
        cost += AssistantClient.cost(usage)
    }

    static var system: String { AgentServer.instructions + """


        You are the editor's command bar: the user typed a short instruction while editing. Carry \
        it out with the tools straight away, without asking for confirmation (the user can undo). \
        The project overview is in the first message, so you often don't need get_overview. When \
        you're done, reply in one or two short, plain sentences saying what you did (or what you \
        couldn't do and why). No markdown.
        """ }
}

/// Requests to Claude's Messages API (`POST /v1/messages`), for the command bar's assistant,
/// New Short with AI and subtitle translation. There's no official Anthropic SDK for Swift,
/// so it's plain URLSession. With OpenAI chosen in Settings, the same requests go to OpenAI
/// instead, translated both ways by `OpenAIChat`.
nonisolated struct AssistantClient {
    let apiKey: String
    /// Whose models answer; the one chosen in Settings unless given.
    var provider: AIProvider = .chosen
    /// Where requests go instead of the provider's API (tests); nil = the API, or `testURL`.
    var endpoint: URL? = nil

    /// The Claude models to choose from (Settings ▸ API Keys ▸ Model).
    enum Model: String, CaseIterable, Identifiable {
        case opus56 = "claude-opus-5-6", sonnet56 = "claude-sonnet-5-6"
        case opus = "claude-opus-5-5", sonnet = "claude-sonnet-5-5", haiku = "claude-haiku-5-5"
        var id: String { rawValue }
        var name: String {
            switch self {
            case .opus56: "Claude Opus 5.6 (best)"
            case .sonnet56: "Claude Sonnet 5.6 (half the price)"
            case .opus: "Claude Opus 5.5"
            case .sonnet: "Claude Sonnet 5.5"
            case .haiku: "Claude Haiku 5.5 (cheapest, simpler edits)"
            }
        }
        /// USD per million tokens (input, output), for the costs shown (NFR-007).
        var price: (input: Double, output: Double) {
            switch self {
            case .opus56, .opus: (4, 20)
            case .sonnet56, .sonnet: (2, 10)
            case .haiku: (0.1, 0.5)
            }
        }
        /// Whether the API can retry on another model when a safety check declines a request
        /// (`fallbacks`). Haiku has no such fallback, and the field is refused there.
        var hasFallbacks: Bool { self != .haiku }
    }

    static let modelKey = "ClaudeModel"
    /// The chosen Claude model (Opus unless changed).
    static var chosen: Model { UserDefaults.app.string(forKey: modelKey).flatMap(Model.init(rawValue:)) ?? .opus }
    /// The model id for a request: the chosen Claude model, or the chosen OpenAI model.
    static var model: String { model(for: .chosen) }
    static func model(for provider: AIProvider) -> String {
        provider == .openAI ? OpenAIChat.model ?? "" : chosen.rawValue
    }
    static var price: (input: Double, output: Double) { chosen.price }

    /// For a request body: "retry on a suitable model if a safety classifier declines", when
    /// the chosen model has that (with `fallbackBeta` as the request's beta header). Claude only.
    static var fallbackFields: [String: Any] { fallbackFields(for: .chosen) }
    static var fallbackBeta: String? { fallbackBeta(for: .chosen) }
    static func fallbackFields(for provider: AIProvider, model: Model = chosen) -> [String: Any] {
        provider == .anthropic && model.hasFallbacks ? ["fallbacks": "default"] : [:]
    }
    static func fallbackBeta(for provider: AIProvider, model: Model = chosen) -> String? {
        provider == .anthropic && model.hasFallbacks ? "server-side-fallback-2026-07-01" : nil
    }

    /// The Claude model that makes animations (Settings ▸ API Keys ▸ Animations): its own
    /// choice, since animations gain most from the strongest model; "" = the main model.
    static let animationModelKey = "AnimationModel"
    static var animationModel: Model {
        UserDefaults.app.string(forKey: animationModelKey).flatMap(Model.init(rawValue:)) ?? chosen
    }

    /// What a reply cost in USD, from its `usage`. Cache writes cost 1.25× input, cache reads 0.05×.
    /// 0 with OpenAI: the app doesn't know the prices of every OpenAI model, so no cost is shown.
    /// `model`: whose prices (the chosen model unless given).
    static func cost(_ usage: [String: Any]?, provider: AIProvider = .chosen, model: Model? = nil) -> Double {
        guard let usage, provider == .anthropic else { return 0 }
        let price = (model ?? chosen).price
        func n(_ k: String) -> Double { (usage[k] as? NSNumber)?.doubleValue ?? 0 }
        let input = n("input_tokens") + 1.25 * n("cache_creation_input_tokens") + 0.05 * n("cache_read_input_tokens")
        return (input * price.input + n("output_tokens") * price.output) / 1_000_000
    }

    enum Failure: LocalizedError {
        case http(Int, String), badReply, noModel
        var errorDescription: String? {
            switch self {
            case .http(let code, let detail): "The assistant failed (\(code)): \(detail)"
            case .badReply: "The assistant's reply couldn't be read."
            case .noModel: "Choose an OpenAI model in Settings (⌘,) ▸ API Keys."
            }
        }
    }

    /// A stand-in server for testing (`-AssistantURL`), instead of the real API.
    static var testURL: URL? { UserDefaults.app.string(forKey: "AssistantURL").flatMap(URL.init(string:)) }

    /// Sends one request body and returns the reply. Rate limits and server hiccups (429, 5xx,
    /// 529 overloaded) are retried a few times, waiting as long as the API asks.
    /// - Parameter beta: an `anthropic-beta` header, if the request uses a beta feature.
    func send(_ body: Data, beta: String? = nil, timeout: TimeInterval = 180) async throws -> Data {
        if provider == .openAI { return try await sendToOpenAI(body, timeout: timeout) }
        var req = URLRequest(url: endpoint ?? Self.testURL ?? URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        if let beta { req.setValue(beta, forHTTPHeaderField: "anthropic-beta") }
        req.httpBody = body
        var attempt = 0
        while true {
            let (data, response) = try await URLSession.shared.data(for: req)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status == 200 { return data }
            attempt += 1
            guard status == 429 || status >= 500, attempt < 4 else {
                let message = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])
                    .flatMap { ($0["error"] as? [String: Any])?["message"] as? String } ?? String(decoding: data.prefix(300), as: UTF8.self)
                throw Failure.http(status, message)
            }
            let wait = Double(http?.value(forHTTPHeaderField: "retry-after") ?? "") ?? pow(2, Double(attempt))
            try await Task.sleep(for: .seconds(wait))
        }
    }

    /// `send` for OpenAI: the Messages request as a Chat Completions one, and the reply back in
    /// the Messages shape (`OpenAIChat`). Same retries as for Claude.
    private func sendToOpenAI(_ body: Data, timeout: TimeInterval) async throws -> Data {
        guard let messages = try JSONSerialization.jsonObject(with: body) as? [String: Any] else { throw Failure.badReply }
        guard (messages["model"] as? String)?.isEmpty == false else { throw Failure.noModel }
        var request = OpenAIChat.request(messages)
        var req = URLRequest(url: endpoint ?? Self.testURL ?? OpenAIChat.endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        var attempt = 0
        while true {
            req.httpBody = try JSONSerialization.data(withJSONObject: request)
            let (data, response) = try await URLSession.shared.data(for: req)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status == 200 {
                guard let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.badReply }
                return try JSONSerialization.data(withJSONObject: OpenAIChat.reply(reply))
            }
            let message = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])
                .flatMap { ($0["error"] as? [String: Any])?["message"] as? String } ?? String(decoding: data.prefix(300), as: UTF8.self)
            // A model that doesn't reason refuses `reasoning_effort`: ask again without it.
            if status == 400, message.contains("reasoning_effort"), request["reasoning_effort"] != nil {
                request["reasoning_effort"] = nil
                continue
            }
            attempt += 1
            guard status == 429 || status >= 500, attempt < 4 else { throw Failure.http(status, message) }
            let wait = Double(http?.value(forHTTPHeaderField: "retry-after") ?? "") ?? pow(2, Double(attempt))
            try await Task.sleep(for: .seconds(wait))
        }
    }
}
