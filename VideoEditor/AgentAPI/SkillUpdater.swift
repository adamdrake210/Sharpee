import Foundation
import EditorCore

/// Update Skill from My Changes (AI-006): one Claude call that rewrites a skill from the user's
/// corrections to the AI's edit (`SkillFeedback` finds them and writes the request).
nonisolated enum SkillUpdater {
    struct Answer: Equatable {
        /// What Claude changed in the skill and why, one "- " line each.
        var summary: String
        /// The whole new skill text (without the name/use-when header).
        var body: String
        var cost: Double
    }

    enum Failure: LocalizedError {
        case refused, badReply
        var errorDescription: String? {
            switch self {
            case .refused: "Claude declined to rewrite the skill."
            case .badReply: "Claude's answer couldn't be read. Try again."
            }
        }
    }

    static func ask(skill: Skill, changes: [String], note: String, apiKey: String) async throws -> Answer {
        let body = ([
            "model": AssistantClient.model,
            "max_tokens": 16000,
            // Medium: it has to spot patterns in the corrections, not just list them.
            "output_config": ["effort": "medium", "format": ["type": "json_schema", "schema": SkillFeedback.answerSchema]],
            "messages": [["role": "user", "content": SkillFeedback.prompt(skill: skill, changes: changes, note: note)]],
        ] as [String: Any]).merging(AssistantClient.fallbackFields) { a, _ in a }
        let data = try await AssistantClient(apiKey: apiKey).send(try JSONSerialization.data(withJSONObject: body),
                                                                  beta: AssistantClient.fallbackBeta, timeout: 300)
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> Answer {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.badReply }
        if json["stop_reason"] as? String == "refusal" { throw Failure.refused }
        // The answer is the text block (thinking blocks come first).
        let content = json["content"] as? [[String: Any]] ?? []
        guard let text = content.first(where: { $0["type"] as? String == "text" })?["text"] as? String,
              let reply = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let summary = reply["summary"] as? String,
              let body = reply["body"] as? String,
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.badReply }
        return Answer(summary: summary.trimmingCharacters(in: .whitespacesAndNewlines),
                      body: body.trimmingCharacters(in: .whitespacesAndNewlines),
                      cost: AssistantClient.cost(json["usage"] as? [String: Any]))
    }
}
