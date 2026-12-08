import Foundation
import Observation

/// Build-time configuration for Lang Coach Cloud (the proxy in `server/`).
enum HostedConfig {
    /// The deployed proxy (Cloud Run service `langcoach`, project `byisaac`,
    /// us-west1). Empty hides Lang Coach Cloud from setup; a URL entered in
    /// Settings (developer mode) overrides this.
    static let defaultBaseURL = "https://langcoach-1023774352343.us-west1.run.app"
}

/// The signed-in state for Lang Coach Cloud: the server URL, this person's
/// revocable token (Keychain), and their remaining allowance.
///
/// Anyone can turn it on (`register`): the server gives each device a free,
/// capped allowance. Invited people (`redeem`) can get larger caps.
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
    /// Set when the server says the allowance is used up, until it resets; while
    /// it's in the future, `Coach` answers some other way instead of asking.
    private(set) var spentUntil: Date?
    private(set) var spentMessage: String?

    var isAllowanceSpent: Bool { spentUntil.map { $0 > .now } ?? false }

    /// The error to report while the allowance is spent.
    var spentError: LLMError {
        .allowanceUsed(message: spentMessage ?? HostedClient.allowanceMessage(resetsAt: spentUntil), resetsAt: spentUntil)
    }

    /// "today's allowance … until 4:00 PM" for the on-device fallback banner.
    var spentNotice: String {
        guard let spentUntil else { return "Lang Coach Cloud's allowance is used up for now" }
        if HostedClient.isDaily(spentUntil) {
            return "Today's Lang Coach Cloud allowance is used up until \(spentUntil.formatted(date: .omitted, time: .shortened))"
        }
        return "This month's Lang Coach Cloud allowance is used up until \(spentUntil.formatted(.dateTime.month(.wide).day()))"
    }

    func markAllowanceSpent(_ message: String, until resetsAt: Date?) {
        spentMessage = message
        // No reset time from the server: ask again in an hour.
        spentUntil = resetsAt ?? Date.now.addingTimeInterval(3600)
    }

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

    /// Turn on the free allowance for this device — no invite needed.
    func register(deviceName: String) async throws {
        struct Body: Encodable { var device_name: String }
        try await signIn(path: "v1/auth/register", body: Body(device_name: deviceName))
    }

    /// Exchange an invite code for this device's token.
    func redeem(inviteCode: String, deviceName: String) async throws {
        struct Body: Encodable { var invite_code: String; var device_name: String }
        try await signIn(path: "v1/auth/redeem", body: Body(invite_code: inviteCode, device_name: deviceName))
    }

    private struct SignInReply: Decodable { var token: String; var label: String }

    private func signIn(path: String, body: some Encodable) async throws {
        guard let baseURL else {
            throw LLMError.hosted(code: "no_server", message: "Enter the server address first (it must start with https://).", retryable: false)
        }
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await HTTPHelper.session.data(for: request)
        try HostedClient.validate(response, data: data)
        let reply = try JSONDecoder().decode(SignInReply.self, from: data)
        // Unsigned builds have no Keychain access; don't claim to be signed in then.
        guard Keychain.set(reply.token, account: Self.tokenAccount) else {
            throw LLMError.hosted(code: "keychain", message: "This device's Keychain wouldn't store Lang Coach Cloud's access token, so it can't be turned on here.", retryable: false)
        }
        UserDefaults.standard.set(reply.label, forKey: Self.labelKey)
        label = reply.label
        isSignedIn = true
        spentUntil = nil
        spentMessage = nil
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
            throw LLMError.hosted(code: code, message: "This device's Lang Coach Cloud access was turned off. Turn it on again in Settings.", retryable: false)
        }
        allowance = try JSONDecoder().decode(Allowance.self, from: data)
    }

    /// Turn Lang Coach Cloud off: the server deletes this device's access (its
    /// token and device name), then the token is forgotten here. Best effort:
    /// offline, the token is still forgotten, so nothing on this device can use it.
    func turnOff() async {
        if let baseURL, let token {
            var request = URLRequest(url: baseURL.appendingPathComponent("v1/me"))
            request.httpMethod = "DELETE"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            _ = try? await HTTPHelper.session.data(for: request)
        }
        signOut()
    }

    func signOut() {
        Keychain.delete(account: Self.tokenAccount)
        UserDefaults.standard.removeObject(forKey: Self.labelKey)
        label = nil
        allowance = nil
        isSignedIn = false
        spentUntil = nil
        spentMessage = nil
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
            struct Detail: Decodable { var code: String; var message: String; var resets_at: String? }
            var error: Detail
        }
        if let envelope = try? JSONDecoder().decode(Envelope.self, from: data) {
            if envelope.error.code == "budget_exceeded" {
                // The server words its reset time in UTC; say it in local time instead.
                let resetsAt = envelope.error.resets_at.flatMap { ISO8601DateFormatter().date(from: $0) }
                throw LLMError.allowanceUsed(message: allowanceMessage(resetsAt: resetsAt), resetsAt: resetsAt)
            }
            let transient: Set<String> = ["rate_limited", "upstream_error", "upstream_timeout"]
            throw LLMError.hosted(code: envelope.error.code, message: envelope.error.message,
                                  retryable: transient.contains(envelope.error.code))
        }
        try HTTPHelper.validate(response, data: data)
    }

    /// Whether a reset time is the daily one (rather than the monthly one).
    static func isDaily(_ resetsAt: Date) -> Bool {
        resetsAt.timeIntervalSinceNow < 26 * 3600
    }

    static func allowanceMessage(resetsAt: Date?) -> String {
        let stillWorks = "Flashcards, drills and saved sentences still work, or add your own free Gemini key in Settings."
        guard let resetsAt else {
            return "You've used your Lang Coach Cloud allowance for now. \(stillWorks)"
        }
        if isDaily(resetsAt) {
            return "You've used today's Lang Coach Cloud allowance. It resets at \(resetsAt.formatted(date: .omitted, time: .shortened)). \(stillWorks)"
        }
        return "You've used this month's Lang Coach Cloud allowance. It resets on \(resetsAt.formatted(.dateTime.month(.wide).day())). \(stillWorks)"
    }
}
