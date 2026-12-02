import Foundation

struct ClaudeClient: LLMClient {
    let apiKey: String
    let model: String

    func send(system: String, messages: [ChatMessage], temperature: Double?) async throws -> String {
        guard let url = URL(string: "https://api.anthropic.com/v1/messages") else {
            throw LLMError.badResponse("invalid URL")
        }

        let apiMessages: [[String: Any]] = messages.map { msg in
            [
                "role": msg.role == .assistant ? "assistant" : "user",
                "content": msg.content,
            ]
        }

        var body: [String: Any] = [
            "model": model,
            // Thinking is on by default on current models and counts against
            // this ceiling, so leave room beyond the visible reply.
            "max_tokens": 8000,
            "messages": apiMessages,
        ]
        if !system.isEmpty { body["system"] = system }
        // `temperature` is deliberately not sent: current Claude models reject
        // non-default sampling parameters with a 400.
        _ = temperature
        // These are short coaching tasks; low effort keeps them fast and cheap.
        // (The 4.5-generation models don't accept the effort parameter.)
        if !model.contains("-4-5") {
            body["output_config"] = ["effort": "low"]
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await HTTPHelper.session.data(for: request)
        try HTTPHelper.validate(response, data: data)

        guard
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let content = json["content"] as? [[String: Any]]
        else {
            throw LLMError.badResponse(String(data: data, encoding: .utf8) ?? "—")
        }
        let text = content.compactMap { block -> String? in
            guard block["type"] as? String == "text" else { return nil }
            return block["text"] as? String
        }.joined()
        guard !text.isEmpty else {
            let reason = json["stop_reason"] as? String ?? "unknown"
            throw LLMError.badResponse("Claude returned no text (stop reason: \(reason)).")
        }
        return text
    }
}
