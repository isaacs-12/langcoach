import Foundation

/// A chat message exchanged with the model.
struct ChatMessage: Identifiable, Equatable, Codable {
    enum Role: String, Codable { case user, assistant, system }

    var id = UUID()
    var role: Role
    var content: String
}

/// Which of the two cost tiers a request belongs to (see CLAUDE.md, "Two-tier
/// model routing"): `chat` is the quality-sensitive conversation model, `quick`
/// the cheap model for grading, generation and distillation.
enum ModelTier: String {
    case chat
    case quick
}

enum LLMProviderKind: String, CaseIterable, Identifiable, Codable {
    /// Lang Coach Cloud: the maintainer-hosted, budget-capped proxy. The app
    /// holds only a revocable per-person token — never a provider API key.
    case hosted
    case gemini
    /// One key for many models, including free ones; the app can get the key by
    /// OAuth sign-in (`OpenRouterAuth`), so nobody has to copy one.
    case openrouter
    case claude
    case openai
    /// Apple's on-device model. No network, no key, no cost.
    case onDevice

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .hosted: return "Lang Coach Cloud"
        case .gemini: return "Google Gemini"
        case .openrouter: return "OpenRouter"
        case .claude: return "Anthropic Claude"
        case .openai: return "OpenAI"
        case .onDevice: return "On-device (Apple Intelligence)"
        }
    }

    /// How Settings' "Powered by" menu names it, saying what each choice needs.
    var menuLabel: String {
        switch self {
        case .hosted: return "Lang Coach Cloud (free)"
        case .onDevice: return "This device (Apple Intelligence)"
        default: return "\(displayName) (your own key)"
        }
    }

    /// Whether the user supplies their own provider API key.
    var usesAPIKey: Bool {
        switch self {
        case .gemini, .openrouter, .claude, .openai: return true
        case .hosted, .onDevice: return false
        }
    }

    /// Keychain account name for this provider's key.
    var keychainAccount: String { "apikey.\(rawValue)" }

    /// The default high-quality model, used for conversation where output quality matters.
    var defaultModel: String {
        switch self {
        case .gemini: return "gemini-3.8-flash"
        case .openrouter: return "google/gemma-4-31b-it:free"
        case .claude: return "claude-sonnet-5-5"
        case .openai: return "gpt-6.2-sol"
        case .hosted: return "chat"
        case .onDevice: return "on-device"
        }
    }

    /// The default cheap/fast model, used for grading, sentence generation, vocab
    /// extraction, and note distillation where cost matters more than nuance.
    var defaultQuickModel: String {
        switch self {
        case .gemini: return "gemini-3.5-flash-lite"
        // Free models share a daily request cap, so both tiers use the same one.
        case .openrouter: return "google/gemma-4-31b-it:free"
        case .claude: return "claude-haiku-5-5"
        case .openai: return "gpt-6-luna"
        case .hosted: return "quick"
        case .onDevice: return "on-device"
        }
    }

    var suggestedModels: [String] {
        switch self {
        case .gemini: return ["gemini-4-carbon", "gemini-3.8-flash", "gemini-3.6-flash", "gemini-3.5-flash-lite"]
        case .openrouter: return [
            // Free (rate-limited; :free ids change over time).
            "google/gemma-4-31b-it:free", "google/gemma-4-26b-a4b-it:free",
            "nvidia/nemotron-3-ultra-550b-a55b:free",
            // Paid, once the account has credits.
            "google/gemini-3.5-flash", "google/gemini-3.5-flash-lite",
            "anthropic/claude-haiku-4.5", "openai/gpt-4o-mini",
        ]
        case .claude: return ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"]
        case .openai: return ["gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna"]
        case .hosted, .onDevice: return []
        }
    }

    var apiKeyURL: String {
        switch self {
        case .gemini: return "https://aistudio.google.com/app/apikey"
        case .openrouter: return "https://openrouter.ai/settings/keys"
        case .claude: return "https://console.anthropic.com/settings/keys"
        case .openai: return "https://platform.openai.com/api-keys"
        case .hosted, .onDevice: return ""
        }
    }
}

enum LLMError: LocalizedError {
    case missingKey(LLMProviderKind)
    case badResponse(String)
    case http(Int, String)
    /// No connection and no on-device model to fall back to.
    case offline
    /// The on-device model can't be used (unsupported device, still downloading, …).
    case onDeviceUnavailable(String)
    /// A structured refusal from Lang Coach Cloud (paused, bad token…).
    case hosted(code: String, message: String, retryable: Bool)
    /// Lang Coach Cloud's daily or monthly allowance is used up until `resetsAt`.
    case allowanceUsed(message: String, resetsAt: Date?)
    /// A cloud provider is set up, but the user hasn't agreed to send it their data yet.
    case needsConsent(LLMProviderKind)

    var errorDescription: String? {
        switch self {
        case .missingKey(let p):
            switch p {
            case .hosted: return "Lang Coach Cloud isn't turned on for this device yet. Turn it on in Settings."
            case .onDevice: return "The on-device model isn't available on this device."
            default: return "No API key set for \(p.displayName). Add one in Settings."
            }
        case .badResponse(let msg):
            return "Unexpected response from the model: \(msg)"
        case .http(let code, let body):
            return "Request failed (HTTP \(code)): \(body)"
        case .offline:
            return "You're offline. AI coaching needs a connection — flashcards, drills, the number trainer and saved sentences all still work."
        case .onDeviceUnavailable(let why):
            return "On-device AI isn't available: \(why)"
        case .hosted(_, let message, _):
            return message
        case .allowanceUsed(let message, _):
            return message
        case .needsConsent(let p):
            return "AI coaching is off until you allow Lang Coach to send your practice to \(p.displayName). Tap Set up to review."
        }
    }

    /// Failures where answering on-device beats failing: no connection, or Lang
    /// Coach Cloud's allowance is used up for now.
    var allowsDeviceFallback: Bool {
        switch self {
        case .offline, .allowanceUsed: return true
        default: return false
        }
    }

    /// Transient failures worth retrying: rate limits (429) and server-side
    /// errors (5xx, e.g. Gemini's 503 "high demand"). Key/4xx errors are not.
    var isRetryable: Bool {
        switch self {
        case .http(let code, _): return code == 429 || (500...599).contains(code)
        case .hosted(_, _, let retryable): return retryable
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

enum HTTPHelper {
    static func validate(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? "—"
            throw LLMError.http(http.statusCode, String(body.prefix(500)))
        }
    }

    /// A session for model calls: fails fast when offline instead of hanging
    /// for the default 60 seconds, and never caches request bodies to disk.
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()
}
