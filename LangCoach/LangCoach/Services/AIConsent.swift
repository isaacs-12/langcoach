import Foundation

/// The user's OK to send their practice (what they type, and the parts of their
/// lesson notes a task needs) to a cloud AI provider. App Review guideline
/// 5.1.2(i) requires asking — naming who receives the data — before personal
/// data goes to a third-party AI, so nothing is sent to a provider until it has
/// been granted here. One yes per provider, per device (like the provider choice).
enum AIConsent {
    private static func key(_ kind: LLMProviderKind) -> String { "ai.consent.\(kind.rawValue)" }

    static func isGranted(for kind: LLMProviderKind) -> Bool {
        if kind == .onDevice { return true }
        return UserDefaults.standard.bool(forKey: key(kind)) && (!requiresAdult(kind) || isAdultConfirmed)
    }

    // MARK: Age

    /// Lang Coach Cloud runs on Google's Gemini API, whose terms bar services
    /// likely to be used by people under 18, so turning it on asks the user to
    /// confirm they're 18 or older. With their own key, a provider's age terms
    /// are between the user and that provider; on-device has none.
    static func requiresAdult(_ kind: LLMProviderKind) -> Bool { kind == .hosted }

    private static let adultKey = "ai.confirmedAdult"

    static var isAdultConfirmed: Bool { UserDefaults.standard.bool(forKey: adultKey) }

    static func confirmAdult() { UserDefaults.standard.set(true, forKey: adultKey) }

    /// Said next to the button that turns Lang Coach Cloud on or allows it:
    /// pressing it is the user's declaration ("Turning it on confirms…").
    static func adultLine(_ action: String) -> String {
        "\(action) confirms you're 18 or older, as Google's terms for Gemini require."
    }

    /// The disclosure for `kind`, plus the age line when it needs one.
    static func agreement(for kind: LLMProviderKind, action: String) -> String {
        let text = disclosure(for: kind)
        return requiresAdult(kind) ? "\(text) \(adultLine(action))" : text
    }

    static func grant(for kind: LLMProviderKind) {
        guard kind != .onDevice else { return }
        UserDefaults.standard.set(true, forKey: key(kind))
    }

    /// Who receives what, in one or two sentences — shown wherever the user agrees.
    static func disclosure(for kind: LLMProviderKind) -> String {
        let what = "To coach you, Lang Coach sends what you type and the parts of your lesson notes a task needs"
        switch kind {
        case .hosted:
            return "\(what) to Lang Coach Cloud, which passes them to Google Gemini for an answer. Lang Coach Cloud doesn't keep them, and Google doesn't use them to train its models."
        case .gemini:
            return "\(what) to Google Gemini, using your key. On Google's free tier, Google may use them to improve its models."
        case .openrouter:
            return "\(what) to OpenRouter, which passes them to the provider of the model you use. Some free models' providers may keep them."
        case .claude:
            return "\(what) to Anthropic, using your key."
        case .openai:
            return "\(what) to OpenAI, using your key."
        case .onDevice:
            return "Everything runs on this device. Nothing is sent anywhere."
        }
    }
}
