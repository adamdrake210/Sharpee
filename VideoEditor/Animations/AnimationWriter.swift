import Foundation
import EditorCore

/// Asks the AI for an animation page (ANIM-001): one request with the brief (the rules, the
/// style, what to make or change) and a structured answer, `{name, html}`. Uses the animation
/// model chosen in Settings with Claude, or the chosen OpenAI model.
nonisolated struct AnimationWriter {
    let apiKey: String
    /// Where the request goes instead of the provider's API (tests); nil = the API.
    var endpoint: URL? = nil
    var provider: AIProvider = .chosen

    enum Failure: LocalizedError {
        case refused, badReply, http(Int, String)
        var errorDescription: String? {
            switch self {
            case .refused: "The AI declined to make this animation."
            case .badReply: "The AI's answer wasn't an animation page. Try again, or describe it differently."
            case .http(let code, let detail): "The animation couldn't be made (\(code)): \(detail)"
            }
        }
    }

    struct Page { var name: String; var html: String; var cost: Double }

    /// The model id to ask: the animation model (Claude) or the chosen OpenAI model.
    var modelID: String {
        provider == .openAI ? OpenAIChat.model ?? "" : AssistantClient.animationModel.rawValue
    }

    func write(_ brief: AnimationBrief) async throws -> Page {
        let claude = AssistantClient.animationModel
        let body = ([
            "model": modelID,
            "max_tokens": 32000,
            "system": brief.system,
            "output_config": ["effort": "high", "format": ["type": "json_schema", "schema": AnimationBrief.schema]],
            "messages": [["role": "user", "content": brief.user]],
        ] as [String: Any]).merging(AssistantClient.fallbackFields(for: provider, model: claude)) { a, _ in a }

        let data: Data
        do {
            data = try await AssistantClient(apiKey: apiKey, provider: provider, endpoint: endpoint)
                .send(try JSONSerialization.data(withJSONObject: body),
                      beta: AssistantClient.fallbackBeta(for: provider, model: claude), timeout: 600)
        } catch AssistantClient.Failure.http(let status, let message) {
            throw Failure.http(status, message)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.badReply }
        if json["stop_reason"] as? String == "refusal" { throw Failure.refused }
        let cost = AssistantClient.cost(json["usage"] as? [String: Any], provider: provider, model: claude)
        // The answer is the text block (thinking blocks come first).
        let content = json["content"] as? [[String: Any]] ?? []
        guard let text = content.first(where: { $0["type"] as? String == "text" })?["text"] as? String,
              let page = AnimationBrief.parse(text) else { throw Failure.badReply }
        return Page(name: page.name, html: page.html, cost: cost)
    }
}
