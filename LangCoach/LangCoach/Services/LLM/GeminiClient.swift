import Foundation

struct GeminiClient: LLMClient {
    let apiKey: String
    let model: String

    func send(system: String, messages: [ChatMessage], temperature: Double?) async throws -> String {
        let urlString = "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent"
        guard let components = URLComponents(string: urlString) else {
            throw LLMError.badResponse("invalid URL")
        }
        guard let url = components.url else { throw LLMError.badResponse("invalid URL") }

        let contents: [[String: Any]] = messages.map { msg in
            [
                "role": msg.role == .assistant ? "model" : "user",
                "parts": [["text": msg.content]],
            ]
        }

        var body: [String: Any] = ["contents": contents]
        if !system.isEmpty {
            body["system_instruction"] = ["parts": [["text": system]]]
        }
        body["generationConfig"] = ["temperature": temperature ?? 0.7]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Header, not `?key=` — query strings end up in proxy and server logs.
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await HTTPHelper.session.data(for: request)
        try HTTPHelper.validate(response, data: data)

        guard
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let candidates = json["candidates"] as? [[String: Any]],
            let first = candidates.first,
            let content = first["content"] as? [String: Any],
            let parts = content["parts"] as? [[String: Any]]
        else {
            throw LLMError.badResponse(String(data: data, encoding: .utf8) ?? "—")
        }
        let text = parts.compactMap { $0["text"] as? String }.joined()
        return text
    }
}
