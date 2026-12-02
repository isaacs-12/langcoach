import Foundation
import Observation

/// Build-time configuration for Lang Coach Cloud (the proxy in `server/`).
enum HostedConfig {
    /// The deployed proxy's base URL, e.g. "https://langcoach-xxxx.a.run.app".
    /// Leave empty until you've deployed `server/`; testers can also paste a
    /// URL in Settings, which overrides this.
    static let defaultBaseURL = ""
}

/// The signed-in state for Lang Coach Cloud: the server URL, this person's
/// revocable token (Keychain), and their remaining allowance.
///
/// The security model is that the app never holds anything worth stealing: no
/// provider API key, only a per-person token whose spend the server hard-caps
/// (per day, per month, and globally) and which the owner can revoke.
@MainActor
@Observable
final class HostedAccount {
    struct Allowance: Decodable, Equatable {
        struct Window: Decodable, Equatable {
            var used_usd: Double
            var limit_usd: Double
            var resets_at: String?

            var fractionUsed: Double { limit_usd > 0 ? min(1, used_usd / limit_usd) : 1 }
        }
        var label: String
        var daily: Window
        var monthly: Window
    }

    private static let tokenAccount = "hosted.token"
    private static let urlKey = "hosted.baseURL"
    private static let labelKey = "hosted.label"

    /// User-entered server URL; empty means "use the built-in default".
    var baseURLOverride: String {
        didSet { UserDefaults.standard.set(baseURLOverride, forKey: Self.urlKey) }
    }
    private(set) var label: String?
    private(set) var allowance: Allowance?
    private(set) var isSignedIn: Bool

    init() {
        baseURLOverride = UserDefaults.standard.string(forKey: Self.urlKey) ?? ""
        label = UserDefaults.standard.string(forKey: Self.labelKey)
        isSignedIn = Keychain.get(account: Self.tokenAccount) != nil
    }

    var baseURL: URL? {
        let raw = baseURLOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = raw.isEmpty ? HostedConfig.defaultBaseURL : raw
        guard let url = URL(string: chosen), url.scheme == "https" || url.host == "localhost" || url.host == "127.0.0.1"
        else { return nil }
        return url
    }

    var token: String? { Keychain.get(account: Self.tokenAccount) }
    var isConfigured: Bool { isSignedIn && baseURL != nil }

    /// Exchange an invite code for this device's token.
    func redeem(inviteCode: String, deviceName: String) async throws {
        guard let baseURL else {
            throw LLMError.hosted(code: "no_server", message: "Enter the server address first (it must start with https://).", retryable: false)
        }
        struct Body: Encodable { var invite_code: String; var device_name: String }
        struct Reply: Decodable { var token: String; var label: String }
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/auth/redeem"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Body(invite_code: inviteCode, device_name: deviceName))
        let (data, response) = try await HTTPHelper.session.data(for: request)
        try HostedClient.validate(response, data: data)
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        Keychain.set(reply.token, account: Self.tokenAccount)
        UserDefaults.standard.set(reply.label, forKey: Self.labelKey)
        label = reply.label
        isSignedIn = true
        try? await refreshAllowance()
    }

    func refreshAllowance() async throws {
        guard let baseURL, let token else { return }
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/me"))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await HTTPHelper.session.data(for: request)
        do {
            try HostedClient.validate(response, data: data)
        } catch let LLMError.hosted(code, _, _) where code == "invalid_token" {
            // Revoked or expired server-side: reflect that rather than failing forever.
            signOut()
            throw LLMError.hosted(code: code, message: "Your Lang Coach Cloud access was removed. Enter a new invite code in Settings.", retryable: false)
        }
        allowance = try JSONDecoder().decode(Allowance.self, from: data)
    }

    func signOut() {
        Keychain.delete(account: Self.tokenAccount)
        UserDefaults.standard.removeObject(forKey: Self.labelKey)
        label = nil
        allowance = nil
        isSignedIn = false
    }
}

/// `LLMClient` for Lang Coach Cloud. The client sends only a *tier*; the server
/// decides which model that maps to and enforces the spend caps.
struct HostedClient: LLMClient {
    let baseURL: URL
    let token: String
    let tier: ModelTier

    func send(system: String, messages: [ChatMessage], temperature: Double?) async throws -> String {
        struct Message: Encodable { var role: String; var content: String }
        struct Body: Encodable {
            var tier: String
            var system: String
            var messages: [Message]
            var temperature: Double?
        }
        struct Reply: Decodable { var text: String }

        let body = Body(
            tier: tier.rawValue,
            system: system,
            messages: messages.map { Message(role: $0.role == .assistant ? "assistant" : "user", content: $0.content) },
            temperature: temperature
        )
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/chat"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await HTTPHelper.session.data(for: request)
        try Self.validate(response, data: data)
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            throw LLMError.badResponse(String(String(data: data, encoding: .utf8)?.prefix(200) ?? "—"))
        }
        return reply.text
    }

    /// Maps the proxy's `{"error": {"code", "message"}}` envelope to `LLMError`.
    /// A spent allowance or a paused service is *not* retryable, even though it
    /// arrives as HTTP 429/503 — retrying would just hammer the server.
    static func validate(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) else { return }
        struct Envelope: Decodable {
            struct Detail: Decodable { var code: String; var message: String }
            var error: Detail
        }
        if let envelope = try? JSONDecoder().decode(Envelope.self, from: data) {
            let transient: Set<String> = ["rate_limited", "upstream_error", "upstream_timeout"]
            throw LLMError.hosted(code: envelope.error.code, message: envelope.error.message,
                                  retryable: transient.contains(envelope.error.code))
        }
        try HTTPHelper.validate(response, data: data)
    }
}
