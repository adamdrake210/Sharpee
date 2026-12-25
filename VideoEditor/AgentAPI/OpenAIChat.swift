import Foundation

/// Which company's models the AI features use (Settings ▸ API Keys ▸ AI provider): Anthropic
/// (Claude) or OpenAI. Each has its own key in the Keychain; the chosen one is used.
nonisolated enum AIProvider: String, CaseIterable, Identifiable {
    case anthropic, openAI = "openai"
    var id: String { rawValue }

    /// Shown in Settings.
    var name: String {
        switch self {
        case .anthropic: "Anthropic (Claude)"
        case .openAI: "OpenAI"
        }
    }
    /// Who did the AI's edits, as History and the toolbar show it.
    var editorName: String {
        switch self {
        case .anthropic: "Claude"
        case .openAI: "OpenAI"
        }
    }

    static let settingKey = "AIProvider"
    /// The chosen provider (Anthropic unless changed).
    static var chosen: AIProvider {
        UserDefaults.app.string(forKey: settingKey).flatMap(AIProvider.init(rawValue:)) ?? .anthropic
    }
}

/// OpenAI support. The app's AI features all write Anthropic Messages API requests (one shape,
/// in one place each); for OpenAI, `AssistantClient.send` passes them through here: the request
/// becomes a Chat Completions request (`POST /v1/chat/completions`), and the reply is turned
/// back into the Messages shape (content blocks, `stop_reason`, `usage`), so every caller reads
/// it as before. Plain functions on JSON dictionaries, so they're easy to test.
nonisolated enum OpenAIChat {
    static let endpoint = URL(string: "https://api.openai.com/v1/chat/completions")!

    /// The chosen OpenAI model's id (Settings ▸ API Keys), or nil before one is chosen.
    static let modelKey = "OpenAIModel"
    static var model: String? {
        UserDefaults.app.string(forKey: modelKey).flatMap { $0.isEmpty ? nil : $0 }
    }

    // MARK: Request

    /// A Messages API request body as a Chat Completions one. What OpenAI has no equivalent for
    /// (prompt caching marks, Anthropic's safety fallbacks) is left out.
    static func request(_ body: [String: Any]) -> [String: Any] {
        var messages: [[String: Any]] = []
        if let system = body["system"] as? String, !system.isEmpty {
            messages.append(["role": "system", "content": system])
        }
        for message in body["messages"] as? [[String: Any]] ?? [] {
            messages += convert(message)
        }
        var out: [String: Any] = ["model": body["model"] ?? "", "messages": messages]
        if let max = body["max_tokens"] { out["max_completion_tokens"] = max }
        if let tools = body["tools"] as? [[String: Any]], !tools.isEmpty {
            out["tools"] = tools.map { tool in
                ["type": "function", "function": [
                    "name": tool["name"] ?? "",
                    "description": tool["description"] ?? "",
                    "parameters": tool["input_schema"] ?? ["type": "object", "properties": [String: Any]()],
                ]]
            }
        }
        let config = body["output_config"] as? [String: Any] ?? [:]
        // How hard to think. OpenAI's levels stop at "high". Models that don't reason refuse
        // the field; `AssistantClient.send` then asks again without it.
        if let effort = config["effort"] as? String {
            out["reasoning_effort"] = ["low", "medium", "high"].contains(effort) ? effort : "high"
        }
        // A reply that must match a JSON schema (translations, B-roll choice, skill rewrite).
        // The app's schemas already list every property as required, as strict mode wants.
        if let format = config["format"] as? [String: Any], format["type"] as? String == "json_schema",
           let schema = format["schema"] {
            out["response_format"] = ["type": "json_schema",
                                      "json_schema": ["name": "answer", "strict": true, "schema": schema]]
        }
        return out
    }

    /// One Messages API message as one or more chat messages. Tool results become "tool"
    /// messages (they must come straight after the assistant's tool calls), and the assistant's
    /// tool use becomes `tool_calls`.
    private static func convert(_ message: [String: Any]) -> [[String: Any]] {
        let role = message["role"] as? String ?? "user"
        guard let blocks = message["content"] as? [[String: Any]] else {
            return [["role": role, "content": message["content"] as? String ?? ""]]
        }
        if role == "assistant" {
            let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                .joined(separator: "\n")
            let calls: [[String: Any]] = blocks.compactMap { block in
                guard block["type"] as? String == "tool_use", let id = block["id"] as? String,
                      let name = block["name"] as? String else { return nil }
                return ["id": id, "type": "function", "function": ["name": name, "arguments": json(block["input"] ?? [:])]]
            }
            var out: [String: Any] = ["role": "assistant", "content": text.isEmpty ? NSNull() : text]
            if !calls.isEmpty { out["tool_calls"] = calls }
            return [out]
        }
        var out: [[String: Any]] = []
        var parts: [[String: Any]] = []
        for block in blocks {
            switch block["type"] as? String {
            case "tool_result":
                let content = block["content"] as? String ?? json(block["content"] ?? "")
                let failed = block["is_error"] as? Bool == true
                out.append(["role": "tool", "tool_call_id": block["tool_use_id"] ?? "",
                            "content": failed ? "Error: \(content)" : content])
            case "text":
                parts.append(["type": "text", "text": block["text"] ?? ""])
            case "image":
                if let source = block["source"] as? [String: Any], let data = source["data"] as? String {
                    let type = source["media_type"] as? String ?? "image/jpeg"
                    parts.append(["type": "image_url", "image_url": ["url": "data:\(type);base64,\(data)"]])
                }
            default:
                break
            }
        }
        if !parts.isEmpty { out.append(["role": role, "content": parts]) }
        return out
    }

    // MARK: Reply

    /// A Chat Completions reply in the Messages API's shape: `content` blocks (text, tool_use),
    /// `stop_reason` (end_turn, tool_use, max_tokens, refusal) and `usage`.
    static func reply(_ reply: [String: Any]) -> [String: Any] {
        let choice = (reply["choices"] as? [[String: Any]])?.first ?? [:]
        let message = choice["message"] as? [String: Any] ?? [:]
        var content: [[String: Any]] = []
        if let text = message["content"] as? String, !text.isEmpty {
            content.append(["type": "text", "text": text])
        }
        let calls = message["tool_calls"] as? [[String: Any]] ?? []
        for call in calls {
            guard let id = call["id"] as? String, let function = call["function"] as? [String: Any],
                  let name = function["name"] as? String else { continue }
            let arguments = (function["arguments"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }
            content.append(["type": "tool_use", "id": id, "name": name, "input": arguments as? [String: Any] ?? [:]])
        }
        let refused = (message["refusal"] as? String).map { !$0.isEmpty } ?? false
        if refused, let why = message["refusal"] as? String { content.append(["type": "text", "text": why]) }
        let stop: String
        switch choice["finish_reason"] as? String {
        case _ where refused: stop = "refusal"
        case _ where !calls.isEmpty: stop = "tool_use"
        case "length": stop = "max_tokens"
        case "content_filter": stop = "refusal"
        default: stop = "end_turn"
        }
        let usage = reply["usage"] as? [String: Any] ?? [:]
        func n(_ value: Any?) -> Int { (value as? NSNumber)?.intValue ?? 0 }
        let cached = n((usage["prompt_tokens_details"] as? [String: Any])?["cached_tokens"])
        return ["content": content, "stop_reason": stop, "usage": [
            "input_tokens": max(0, n(usage["prompt_tokens"]) - cached),
            "cache_read_input_tokens": cached,
            "output_tokens": n(usage["completion_tokens"]),
        ]]
    }

    // MARK: Models

    /// The models the user's key can use for chatting (`GET /v1/models`), newest first.
    /// Models for other jobs (speech, images, embeddings…) and ones that only work through
    /// OpenAI's other API are left out.
    static func chatModels(_ list: [String: Any]) -> [String] {
        let skip = ["audio", "realtime", "transcribe", "tts", "image", "search", "instruct", "embedding",
                    "moderation", "codex", "-pro", "computer-use", "dall-e", "whisper", "babbage", "davinci"]
        let models = (list["data"] as? [[String: Any]] ?? []).compactMap { m -> (String, Int)? in
            guard let id = m["id"] as? String else { return nil }
            let lower = id.lowercased()
            let chat = ["gpt-", "o1", "o3", "o4", "chatgpt-"].contains { lower.hasPrefix($0) }
            guard chat, !skip.contains(where: lower.contains) else { return nil }
            return (id, (m["created"] as? NSNumber)?.intValue ?? 0)
        }
        return models.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }.map(\.0)
    }

    /// Asks OpenAI which models the key can use.
    static func fetchModels(apiKey: String) async throws -> [String] {
        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard status == 200 else {
            let message = (json["error"] as? [String: Any])?["message"] as? String ?? "HTTP \(status)"
            throw AssistantClient.Failure.http(status, message)
        }
        return chatModels(json)
    }

    private static func json(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else {
            return value as? String ?? "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }
}
