import Foundation

/// A chat message exchanged with the model.
struct ChatMessage: Identifiable, Equatable, Codable {
    enum Role: String, Codable { case user, assistant, system }
    var id = UUID()
    var role: Role
    var content: String
}

enum LLMProviderKind: String, CaseIterable, Identifiable, Codable {
    case gemini
    case openrouter
    case apple
    case claude
    case openai

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .gemini: return "Google Gemini"
        case .openrouter: return "OpenRouter"
        case .apple: return "Apple Intelligence (on-device)"
        case .claude: return "Anthropic Claude"
        case .openai: return "OpenAI"
        }
    }

    /// Keychain account name for this provider's key.
    var keychainAccount: String { "apikey.\(rawValue)" }

    /// Whether this provider needs an API key. The on-device model runs locally
    /// and is "ready" when Apple Intelligence is available instead.
    var needsKey: Bool { self != .apple }

    /// The default high-quality model, used for conversation where output quality matters.
    var defaultModel: String {
        switch self {
        case .gemini: return "gemini-2.5-flash"
        case .openrouter: return "google/gemma-4-31b-it:free"
        case .apple: return AppleOnDevice.modelID
        case .claude: return "claude-sonnet-4-6"
        case .openai: return "gpt-4o"
        }
    }

    /// The default cheap/fast model, used for grading, sentence generation, vocab
    /// extraction, and note distillation where cost matters more than nuance.
    var defaultQuickModel: String {
        switch self {
        case .gemini: return "gemini-2.5-flash-lite"
        // Free models share a daily request cap, so both tiers use the same one.
        case .openrouter: return "google/gemma-4-31b-it:free"
        case .apple: return AppleOnDevice.modelID
        case .claude: return "claude-haiku-4-5-20251001"
        case .openai: return "gpt-4o-mini"
        }
    }

    var suggestedModels: [String] {
        switch self {
        case .gemini: return ["gemini-2.5-pro", "gemini-2.5-flash", "gemini-2.5-flash-lite", "gemini-2.0-flash"]
        case .openrouter: return [
            // Free (rate-limited; :free ids change over time).
            "google/gemma-4-31b-it:free", "google/gemma-4-26b-a4b-it:free",
            "nvidia/nemotron-3-ultra-550b-a55b:free",
            // Paid, once the account has credits.
            "google/gemini-3.5-flash", "google/gemini-3.5-flash-lite",
            "anthropic/claude-haiku-4.5", "openai/gpt-4o-mini",
        ]
        case .apple: return [AppleOnDevice.modelID]
        case .claude: return ["claude-opus-4-8", "claude-sonnet-4-6", "claude-haiku-4-5-20251001"]
        case .openai: return ["gpt-4o", "gpt-4o-mini", "gpt-4.1", "gpt-4.1-mini"]
        }
    }

    var apiKeyURL: String {
        switch self {
        case .gemini: return "https://aistudio.google.com/app/apikey"
        case .openrouter: return "https://openrouter.ai/settings/keys"
        case .apple: return ""
        case .claude: return "https://console.anthropic.com/settings/keys"
        case .openai: return "https://platform.openai.com/api-keys"
        }
    }
}

enum LLMError: LocalizedError {
    case missingKey(LLMProviderKind)
    case badResponse(String)
    case http(Int, String)
    /// An on-device (Apple Intelligence) failure, already phrased for the user.
    case onDevice(String, retryable: Bool)

    var errorDescription: String? {
        switch self {
        case .missingKey(let p):
            if p == .apple {
                return "Apple Intelligence isn't available on this \(Platform.deviceName). \(AppleOnDevice.unavailableReason ?? "") Choose another option in \(Self.settingsHint)."
            }
            return "No API key set for \(p.displayName). Add one in \(Self.settingsHint)."
        case .onDevice(let msg, _):
            return msg
        case .badResponse(let msg):
            return "Unexpected response from the model: \(msg)"
        case .http(let code, let body):
            return "Request failed (HTTP \(code)): \(body)"
        }
    }

    private static var settingsHint: String {
        #if os(macOS)
        "Settings (⌘,)"
        #else
        "Settings"
        #endif
    }

    /// Transient failures worth retrying: rate limits (429) and server-side
    /// errors (5xx, e.g. Gemini's 503 "high demand"). Key/4xx errors are not.
    var isRetryable: Bool {
        switch self {
        case .http(let code, _): return code == 429 || (500...599).contains(code)
        case .onDevice(_, let retryable): return retryable
        default: return false
        }
    }
}

/// A provider-agnostic chat interface. Implementations adapt to each vendor's API.
protocol LLMClient {
    /// Sends a system prompt + conversation and returns the assistant's reply text.
    /// `temperature` overrides the client's default sampling temperature when non-nil.
    func send(system: String, messages: [ChatMessage], temperature: Double?) async throws -> String
}

extension LLMClient {
    /// Convenience overload that uses the client's default sampling temperature.
    func send(system: String, messages: [ChatMessage]) async throws -> String {
        try await send(system: system, messages: messages, temperature: nil)
    }
}
