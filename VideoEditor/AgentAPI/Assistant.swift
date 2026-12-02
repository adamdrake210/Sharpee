import Foundation
import Observation
import EditorCore

/// The command bar's assistant (⌘K, QUICK-008, AI-011): Claude carries out a typed instruction
/// ("put the logo512 in the bottom right corner of the whole video") with the same tools
/// agents use over MCP (`AgentTools`), through the user's Anthropic API key.
///
/// It's a tool-use loop: send the instruction with the tools; when Claude asks for a tool,
/// run it in the app and send back the result; repeat until it's finished. Everything one
/// instruction changes is one undo step (AI-009), labelled "Claude" in History.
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

    static let model = "claude-opus-5-5"
    /// USD per million tokens (input, output) for `model`.
    static let price = (input: 4.0, output: 20.0)
    /// Enough rounds for a few dozen edits; a runaway loop stops here.
    static let maxRounds = 25

    func cancel() {
        task?.cancel()
        task = nil
        isRunning = false
        status = nil
    }

    /// Carries out `instruction` in `session`.
    /// `effort`: how hard Claude thinks ("low" for a quick command, "medium" for a batch of
    /// markers).
    func start(_ instruction: String, session: EditorSession, effort: String = "low") {
        cancel()
        reply = nil; error = nil; cost = 0; steps = []
        // Testing: `-AssistantURL http://127.0.0.1:…` sends requests to a stand-in server
        // instead (no key needed, nothing billed, no Keychain prompt).
        guard let key = AssistantClient.testURL != nil ? "test" : APIKeyStore.key else {
            error = "Add your Anthropic API key in Settings (⌘,) to use the assistant."
            return
        }
        let run = UUID()
        runID = run
        isRunning = true
        status = "Thinking…"
        task = Task { [weak self] in
            await self?.loop(instruction, key: key, run: run, session: session, effort: effort)
            self?.isRunning = false
            self?.status = nil
        }
    }

    private func loop(_ instruction: String, key: String, run: UUID, session: EditorSession, effort: String) async {
        let client = AssistantClient(apiKey: key)
        let tools = AgentTools.tools.map { ["name": $0.name, "description": $0.description, "input_schema": $0.schema] }
        // The project as it is now goes with the instruction, so simple requests need no
        // extra round trip to look first.
        let overview = Self.json(AgentTools.overview(session))
        var messages: [[String: Any]] = [[
            "role": "user",
            "content": "<project>\n\(overview)\n</project>\n\nInstruction: \(instruction)",
        ]]

        for _ in 0..<Self.maxRounds {
            guard !Task.isCancelled else { return }
            let body: [String: Any] = [
                "model": Self.model,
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
                if stop == "refusal" { error = "Claude declined this request." }
                if stop == "max_tokens" { error = "The answer got too long and was cut off." }
                return
            }
            // Run each requested tool in the app and send the results back.
            var results: [[String: Any]] = []
            for block in content where block["type"] as? String == "tool_use" {
                guard let id = block["id"] as? String, let name = block["name"] as? String else { continue }
                let input = block["input"] as? [String: Any] ?? [:]
                status = Self.describe(name, input)
                steps.append(Self.describe(name, input).replacingOccurrences(of: "…", with: ""))
                do {
                    let result = try await AgentTools.run(name, input, session: session, agent: "Claude",
                                                          origin: .assistant(cost: nil), run: run)
                    results.append(["type": "tool_result", "tool_use_id": id, "content": Self.json(result)])
                } catch let failure as AgentTools.Failure {
                    results.append(["type": "tool_result", "tool_use_id": id, "content": failure.message, "is_error": true])
                } catch {
                    results.append(["type": "tool_result", "tool_use_id": id, "content": error.localizedDescription, "is_error": true])
                }
            }
            messages.append(["role": "user", "content": results])
            status = "Thinking…"
        }
        error = "Stopped after \(Self.maxRounds) rounds without finishing."
    }

    private func addCost(_ usage: [String: Any]?) {
        guard let usage else { return }
        func n(_ k: String) -> Double { (usage[k] as? NSNumber)?.doubleValue ?? 0 }
        // Cache writes cost 1.25× input, cache reads 0.05× ($0.20 per million).
        let input = n("input_tokens") + 1.25 * n("cache_creation_input_tokens") + 0.05 * n("cache_read_input_tokens")
        cost += (input * Self.price.input + n("output_tokens") * Self.price.output) / 1_000_000
    }

    /// "Adding logo512…", for the status line.
    private static func describe(_ tool: String, _ input: [String: Any]) -> String {
        switch tool {
        case "get_overview": "Looking at the project…"
        case "get_transcript": "Reading the transcript…"
        case "list_library": "Looking in the library…"
        case "add_media": "Adding \(input["file"] as? String ?? "media")…"
        case "add_title": "Adding a title…"
        case "update_item": "Changing an item…"
        case "delete_items": "Removing items…"
        case "cut": "Cutting…"
        case "insert_combo": "Inserting \(input["name"] as? String ?? "a combo")…"
        case "set_scene": "Changing a scene…"
        case "add_captions": "Adding captions…"
        case "seek": "Moving the playhead…"
        case "create_short": "Making the Short…"
        case "shorten_pauses": "Tightening pauses…"
        case "read_skill": "Reading the skill \(input["name"] as? String ?? "")…"
        case "list_skills": "Looking at the skills…"
        case "insert_clips": "Copying the moments…"
        case "copy_items": "Copying items…"
        case "duplicate_video": "Copying the video…"
        case "switch_video": "Opening \(input["name"] as? String ?? "a video")…"
        case "list_markers": "Reading the markers…"
        case "add_marker": "Adding a marker…"
        case "complete_marker": input["status"] as? String == "failed" ? "Noting a marker it couldn't do…" : "Marking a marker done…"
        case "undo": "Undoing…"
        default: "Working…"
        }
    }

    private static func json(_ value: Any) -> String {
        if let s = value as? String { return s }
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else { return "\(value)" }
        return String(decoding: data, as: UTF8.self)
    }

    static var system: String { AgentServer.instructions + """


        You are the editor's command bar: the user typed a short instruction while editing. Carry \
        it out with the tools straight away, without asking for confirmation (the user can undo). \
        The project overview is in the first message, so you often don't need get_overview. When \
        you're done, reply in one or two short, plain sentences saying what you did (or what you \
        couldn't do and why). No markdown.
        """ }
}

/// One request to the Messages API (`POST /v1/messages`). There's no official Anthropic SDK
/// for Swift, so it's plain URLSession, as in `Translator`.
nonisolated struct AssistantClient {
    let apiKey: String

    enum Failure: LocalizedError {
        case http(Int, String), badReply
        var errorDescription: String? {
            switch self {
            case .http(let code, let detail): "The assistant failed (\(code)): \(detail)"
            case .badReply: "The assistant's reply couldn't be read."
            }
        }
    }

    /// A stand-in server for testing (`-AssistantURL`), instead of the real API.
    static var testURL: URL? { UserDefaults.standard.string(forKey: "AssistantURL").flatMap(URL.init(string:)) }

    func send(_ body: Data) async throws -> Data {
        var req = URLRequest(url: Self.testURL ?? URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        req.httpBody = body
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let message = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])
                .flatMap { ($0["error"] as? [String: Any])?["message"] as? String } ?? String(decoding: data.prefix(300), as: UTF8.self)
            throw Failure.http(status, message)
        }
        return data
    }
}
