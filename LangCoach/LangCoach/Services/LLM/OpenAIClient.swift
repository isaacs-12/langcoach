import Foundation

/// OpenAI's Chat Completions API — also used for OpenRouter, which speaks the
/// same protocol at a different endpoint.
struct OpenAIClient: LLMClient {
    let apiKey: String
    let model: String
    var endpoint = URL(string: "https://api.openai.com/v1/chat/completions")!
    var extraHeaders: [String: String] = [:]

    static func openRouter(apiKey: String, model: String) -> OpenAIClient {
        OpenAIClient(
            apiKey: apiKey,
            model: model,
            endpoint: URL(string: "https://openrouter.ai/api/v1/chat/completions")!,
            // Attribution headers OpenRouter uses to name the app on its dashboard.
            extraHeaders: ["HTTP-Referer": "https://github.com/\(UpdateChecker.repo)", "X-Title": "Lang Coach"]
        )
    }

    func send(system: String, messages: [ChatMessage], temperature: Double?) async throws -> String {
        let url = endpoint

        var apiMessages: [[String: String]] = []
        if !system.isEmpty {
            apiMessages.append(["role": "system", "content": system])
        }
        for msg in messages {
            apiMessages.append([
                "role": msg.role == .assistant ? "assistant" : "user",
                "content": msg.content,
            ])
        }

        let body: [String: Any] = [
            "model": model,
            "messages": apiMessages,
            "temperature": temperature ?? 0.7,
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        for (field, value) in extraHeaders { request.setValue(value, forHTTPHeaderField: field) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        try HTTPHelper.validate(response, data: data)

        guard
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choices = json["choices"] as? [[String: Any]],
            let first = choices.first,
            let message = first["message"] as? [String: Any],
            let text = message["content"] as? String
        else {
            throw LLMError.badResponse(String(data: data, encoding: .utf8) ?? "—")
        }
        return text
    }
}

enum HTTPHelper {
    static func validate(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? "—"
            throw LLMError.http(http.statusCode, String(body.prefix(500)))
        }
    }
}
