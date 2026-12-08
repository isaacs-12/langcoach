import Foundation
import Observation

/// Central service that holds LLM settings, resolves where a request should run
/// (the user's cloud provider, Lang Coach Cloud, or the on-device model), and
/// exposes the high-level coaching operations used across the app.
@MainActor
@Observable
final class Coach {
    var providerKind: LLMProviderKind {
        didSet { UserDefaults.standard.set(providerKind.rawValue, forKey: Keys.provider) }
    }
    /// High-quality model used for conversation.
    var model: String {
        didSet { UserDefaults.standard.set(model, forKey: Keys.model) }
    }
    /// Cheap/fast model used for grading, sentence generation, vocab extraction,
    /// and note distillation.
    var quickModel: String {
        didSet { UserDefaults.standard.set(quickModel, forKey: Keys.quickModel) }
    }
    /// When offline (or the cloud provider is unreachable), answer with Apple's
    /// on-device model if the device has one, instead of failing.
    var useOnDeviceWhenOffline: Bool {
        didSet { UserDefaults.standard.set(useOnDeviceWhenOffline, forKey: Keys.onDeviceFallback) }
    }
    /// Bumped whenever a key changes so SwiftUI views recompute `isConfigured`.
    private(set) var keyRevision: Int = 0
    /// Whether the most recent request was answered on-device (shown as a badge).
    private(set) var lastAnswerWasOnDevice = false

    let connectivity: Connectivity
    let hosted: HostedAccount

    private enum Keys {
        static let provider = "settings.provider"
        static let model = "settings.model"
        static let quickModel = "settings.quickModel"
        static let onDeviceFallback = "settings.onDeviceFallback"
    }

    init(connectivity: Connectivity, hosted: HostedAccount) {
        self.connectivity = connectivity
        self.hosted = hosted
        let defaults = UserDefaults.standard
        // "apple" was the on-device provider's id in an earlier build.
        let savedKind = defaults.string(forKey: Keys.provider).map { $0 == "apple" ? LLMProviderKind.onDevice.rawValue : $0 }
        let kind = LLMProviderKind(rawValue: savedKind ?? "") ?? .gemini
        self.providerKind = kind
        // A saved model the provider has since retired would make every request
        // 404; fall back to the current default (didSet doesn't run in init, so
        // the stale value is overwritten the next time the user changes it).
        self.model = RetiredModels.current(defaults.string(forKey: Keys.model), fallback: kind.defaultModel)
        self.quickModel = RetiredModels.current(defaults.string(forKey: Keys.quickModel), fallback: kind.defaultQuickModel)
        self.useOnDeviceWhenOffline = defaults.object(forKey: Keys.onDeviceFallback) as? Bool ?? true
    }

    // MARK: - Readiness

    /// Whether AI coaching can run right now, and how.
    enum Readiness: Equatable {
        /// The chosen cloud provider is set up and reachable.
        case ready
        /// No connection (or no provider), but the on-device model can answer.
        case onDevice
        /// A provider is set up, but there's no connection and no on-device model.
        case offline
        /// Nothing is set up yet.
        case notConfigured
    }

    /// Whether the selected provider has what it needs (a key, a Lang Coach
    /// Cloud token, or an available on-device model).
    var hasCredentials: Bool {
        _ = keyRevision // establish dependency for @Observable
        switch providerKind {
        case .gemini, .openrouter, .claude, .openai:
            return !(Keychain.get(account: providerKind.keychainAccount) ?? "").isEmpty
        case .hosted:
            return hosted.isConfigured
        case .onDevice:
            return OnDeviceModel.isAvailable
        }
    }

    /// The selected provider is set up, but the user hasn't yet agreed to send
    /// it their practice (`AIConsent`), so nothing goes to it until they do.
    var needsConsent: Bool {
        hasCredentials && !AIConsent.isGranted(for: providerKind)
    }

    /// Set up *and* allowed to receive the user's data.
    var isConfigured: Bool {
        hasCredentials && AIConsent.isGranted(for: providerKind)
    }

    func grantConsent(for kind: LLMProviderKind) {
        AIConsent.grant(for: kind)
        keyRevision += 1
    }

    private var canFallBackOnDevice: Bool { useOnDeviceWhenOffline && OnDeviceModel.isAvailable }

    /// A provider the user has their own key for (and allowed), used instead of
    /// Lang Coach Cloud while its allowance is spent.
    private var ownKeyFallback: LLMProviderKind? {
        [LLMProviderKind.gemini, .openrouter, .claude, .openai].first { kind in
            AIConsent.isGranted(for: kind) && !(Keychain.get(account: kind.keychainAccount) ?? "").isEmpty
        }
    }

    /// Lang Coach Cloud's allowance is used up and there's no key of the user's
    /// own to carry on with.
    private var cloudAllowanceBlocked: Bool {
        providerKind == .hosted && hosted.isAllowanceSpent && ownKeyFallback == nil
    }

    var readiness: Readiness {
        if providerKind == .onDevice {
            return OnDeviceModel.isAvailable ? .onDevice : .notConfigured
        }
        if isConfigured {
            guard connectivity.isOnline else { return canFallBackOnDevice ? .onDevice : .offline }
            if cloudAllowanceBlocked, canFallBackOnDevice { return .onDevice }
            return .ready
        }
        return canFallBackOnDevice ? .onDevice : .notConfigured
    }

    /// Whether an AI-backed action can be attempted right now.
    var canUseAI: Bool { readiness == .ready || readiness == .onDevice }

    /// Whether heavier background generation (distilling notes, building
    /// offline packs) should run: only against a real cloud model — the
    /// on-device model is too small to do those jobs well — and not while
    /// Lang Coach Cloud's allowance is spent.
    var canUseCloudAI: Bool { readiness == .ready && !cloudAllowanceBlocked }

    /// Shown while answers come from the on-device model because Lang Coach
    /// Cloud's allowance is spent.
    var isOnDeviceForAllowance: Bool { readiness == .onDevice && cloudAllowanceBlocked }

    // MARK: - API key management

    func key(for kind: LLMProviderKind) -> String {
        Keychain.get(account: kind.keychainAccount) ?? ""
    }

    func setKey(_ value: String, for kind: LLMProviderKind) {
        Keychain.set(value.trimmingCharacters(in: .whitespacesAndNewlines), account: kind.keychainAccount)
        keyRevision += 1
    }

    func switchProvider(to kind: LLMProviderKind) {
        providerKind = kind
        model = kind.defaultModel
        quickModel = kind.defaultQuickModel
        keyRevision += 1
    }

    /// Call after the hosted account changes (redeem / sign out).
    func hostedAccountChanged() { keyRevision += 1 }

    // MARK: - First-run setup

    /// Drives the "Choose how Lang Coach thinks" sheet (`AISetupView`).
    var isShowingSetup = false

    private static let setupDismissedKey = "onboarding.setupDismissed"

    /// Opens the setup sheet automatically only until the user sets up or dismisses it.
    var shouldAutoShowSetup: Bool {
        !isConfigured && !UserDefaults.standard.bool(forKey: Self.setupDismissedKey)
    }

    func markSetupDismissed() {
        UserDefaults.standard.set(true, forKey: Self.setupDismissedKey)
    }

    /// Turns on Lang Coach Cloud's free allowance for this device and switches
    /// to it. Calling this is the user's consent (the caller shows the disclosure).
    func connectCloud() async throws {
        // The button's text is the declaration (`AIConsent.agreement`); never sign up without it.
        guard AIConsent.isAdultConfirmed else { throw LLMError.needsConsent(.hosted) }
        if hosted.isSignedIn {
            // A token from another server, or one that was revoked, can't be reused
            // (the Keychain keeps it across reinstalls): checking it signs it out.
            do {
                try await hosted.refreshAllowance()
            } catch LLMError.hosted(let code, _, _) where code == "invalid_token" {}
        }
        if !hosted.isSignedIn {
            try await hosted.register(deviceName: AppInfo.deviceKind)
        }
        AIConsent.grant(for: .hosted)
        switchProvider(to: .hosted)
    }

    /// Signs in to OpenRouter (OAuth PKCE), stores the returned key, and
    /// switches to OpenRouter.
    func connectOpenRouter() async throws {
        let key = try await OpenRouterAuth.signIn()
        setKey(key, for: .openrouter)
        switchProvider(to: .openrouter)
    }

    /// Checks a pasted Gemini key with a free, read-only call (list models), then
    /// stores it and switches to Gemini. Throws a user-facing error if it fails.
    func connectGemini(key raw: String) async throws {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var components = URLComponents(string: "https://generativelanguage.googleapis.com/v1beta/models")!
        components.queryItems = [URLQueryItem(name: "pageSize", value: "1"), URLQueryItem(name: "key", value: key)]
        let (data, response) = try await HTTPHelper.session.data(from: components.url!)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            if status == 400 || status == 403 || body.contains("API_KEY_INVALID") {
                throw LLMError.badResponse("Google didn't accept that key. Copy it again from AI Studio and paste it here.")
            }
            throw LLMError.http(status, String(body.prefix(300)))
        }
        setKey(key, for: .gemini)
        if providerKind != .gemini { switchProvider(to: .gemini) }
    }

    // MARK: - Client resolution

    private func makeClient(tier: ModelTier) throws -> LLMClient {
        switch providerKind {
        case .gemini, .openrouter, .claude, .openai:
            return try keyClient(providerKind, model: tier == .chat ? model : quickModel)
        case .hosted:
            // Allowance spent: carry on with the user's own key, on its default models.
            if hosted.isAllowanceSpent, let own = ownKeyFallback {
                return try keyClient(own, model: tier == .chat ? own.defaultModel : own.defaultQuickModel)
            }
            guard let url = hosted.baseURL, let token = hosted.token else {
                throw LLMError.missingKey(.hosted)
            }
            return HostedClient(baseURL: url, token: token, tier: tier)
        case .onDevice:
            return OnDeviceClient()
        }
    }

    private func keyClient(_ kind: LLMProviderKind, model modelName: String) throws -> LLMClient {
        let key = Keychain.get(account: kind.keychainAccount) ?? ""
        guard !key.isEmpty else { throw LLMError.missingKey(kind) }
        switch kind {
        case .claude: return ClaudeClient(apiKey: key, model: modelName)
        case .openai: return OpenAIClient(apiKey: key, model: modelName)
        case .openrouter: return OpenAIClient.openRouter(apiKey: key, model: modelName)
        default: return GeminiClient(apiKey: key, model: modelName)
        }
    }

    /// Why a cloud-only job can't run right now.
    private var cloudUnavailableError: LLMError {
        if needsConsent { return .needsConsent(providerKind) }
        if !hasCredentials { return .missingKey(providerKind) }
        if cloudAllowanceBlocked { return hosted.spentError }
        return .offline
    }

    /// Connection-level failures that mean "there is no network", as opposed to
    /// a blip worth retrying.
    private static func isOffline(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .cannotFindHost, .dnsLookupFailed:
            return true
        default:
            return false
        }
    }

    /// Retries a transient-failing LLM call (rate limits, 5xx, dropped
    /// connections) with exponential backoff. Providers like Gemini return 503
    /// "high demand" under load; without this, a single blip silently fails a
    /// distillation or grade. Non-transient errors (bad key, 4xx, no network,
    /// spent allowance) propagate at once.
    private func withRetry<T>(_ operation: () async throws -> T) async throws -> T {
        var delay: UInt64 = 700_000_000 // 0.7s, doubled each attempt
        for attempt in 0..<4 {
            do {
                return try await operation()
            } catch {
                let transient = (error as? LLMError)?.isRetryable
                    ?? (error is URLError && !Self.isOffline(error))
                guard transient, attempt < 3 else { throw error }
                try await Task.sleep(nanoseconds: delay)
                delay *= 2
            }
        }
        throw LLMError.badResponse("exhausted retries")
    }

    /// The single choke point every request goes through: picks cloud vs.
    /// on-device, retries transient failures, and falls back to the on-device
    /// model if the connection turns out to be gone or Lang Coach Cloud's
    /// allowance is spent. `cloudOnly` jobs (background generation the small
    /// on-device model would do badly) fail instead of falling back.
    private func run(
        _ tier: ModelTier, system: String, messages: [ChatMessage], temperature: Double?,
        cloudOnly: Bool = false
    ) async throws -> String {
        switch readiness {
        case .notConfigured:
            throw needsConsent ? LLMError.needsConsent(providerKind) : LLMError.missingKey(providerKind)
        case .offline:
            throw LLMError.offline
        case .onDevice:
            if cloudOnly { throw cloudUnavailableError }
            lastAnswerWasOnDevice = true
            return try await OnDeviceClient().send(system: system, messages: messages, temperature: temperature)
        case .ready:
            do {
                return try await runCloud(tier, system: system, messages: messages, temperature: temperature)
            } catch let error as LLMError where error.allowsDeviceFallback {
                guard !cloudOnly, canFallBackOnDevice else { throw error }
                lastAnswerWasOnDevice = true
                return try await OnDeviceClient().send(system: system, messages: messages, temperature: temperature)
            }
        }
    }

    /// The cloud half of `run`: retries transient failures, reports a lost
    /// connection as `LLMError.offline`, and when Lang Coach Cloud's allowance
    /// runs out, notes it and retries once with the user's own key if they have
    /// one — leaving any on-device fallback to the caller.
    private func runCloud(
        _ tier: ModelTier, system: String, messages: [ChatMessage], temperature: Double?
    ) async throws -> String {
        do {
            return try await sendCloud(tier, system: system, messages: messages, temperature: temperature)
        } catch LLMError.allowanceUsed(let message, let resetsAt) where providerKind == .hosted {
            hosted.markAllowanceSpent(message, until: resetsAt)
            guard ownKeyFallback != nil else { throw LLMError.allowanceUsed(message: message, resetsAt: resetsAt) }
            return try await sendCloud(tier, system: system, messages: messages, temperature: temperature)
        } catch LLMError.hosted(let code, let message, let retryable) where code == "invalid_token" && providerKind == .hosted {
            // Revoked (or from another server): show "turn on" again instead of failing forever.
            hosted.signOut()
            hostedAccountChanged()
            throw LLMError.hosted(code: code, message: message, retryable: retryable)
        }
    }

    private func sendCloud(
        _ tier: ModelTier, system: String, messages: [ChatMessage], temperature: Double?
    ) async throws -> String {
        let client = try makeClient(tier: tier)
        do {
            let text = try await withRetry {
                try await client.send(system: system, messages: messages, temperature: temperature)
            }
            lastAnswerWasOnDevice = false
            return text
        } catch where Self.isOffline(error) {
            throw LLMError.offline
        }
    }

    /// One texting turn. Cloud models get the full prompt and answer in JSON;
    /// the small on-device model gets a short brief, guided output and a
    /// separate correction check (`OnDeviceChat`) — including when a cloud
    /// request falls back to it offline.
    func conversationTurn(
        cloudSystem: String, onDeviceBrief: String, messages: [ChatMessage]
    ) async throws -> ConversationReply {
        switch readiness {
        case .notConfigured:
            throw needsConsent ? LLMError.needsConsent(providerKind) : LLMError.missingKey(providerKind)
        case .offline:
            throw LLMError.offline
        case .onDevice:
            lastAnswerWasOnDevice = true
            return try await OnDeviceChat.turn(brief: onDeviceBrief, messages: messages)
        case .ready:
            do {
                let raw = try await runCloud(.chat, system: cloudSystem, messages: messages, temperature: nil)
                return ConversationReply.parse(raw)
            } catch let error as LLMError where error.allowsDeviceFallback {
                guard canFallBackOnDevice else { throw error }
                lastAnswerWasOnDevice = true
                return try await OnDeviceChat.turn(brief: onDeviceBrief, messages: messages)
            }
        }
    }

    /// Low-level chat entry point. Uses the high-quality conversation model.
    func reply(system: String, messages: [ChatMessage]) async throws -> String {
        try await run(.chat, system: system, messages: messages, temperature: nil)
    }

    /// Single-shot prompt on the high-quality model.
    func complete(system: String, user: String) async throws -> String {
        try await reply(system: system, messages: [ChatMessage(role: .user, content: user)])
    }

    /// Single-shot prompt on the cheap/fast model, for grading and other
    /// utility tasks where cost matters more than nuance.
    /// `cloudOnly` is for background generation: it fails rather than fall back
    /// to the on-device model, which is too small for those jobs.
    func quickComplete(
        system: String, user: String, temperature: Double? = nil, cloudOnly: Bool = false
    ) async throws -> String {
        try await run(.quick, system: system, messages: [ChatMessage(role: .user, content: user)],
                      temperature: temperature, cloudOnly: cloudOnly)
    }

    // MARK: - High-level coaching operations

    /// Extracts vocabulary pairs from a chunk of class notes. Returns JSON-decoded items.
    func extractVocab(from notes: String) async throws -> [ExtractedVocab] {
        let system = """
        You are a Korean language teaching assistant. Extract the most useful \
        vocabulary words and short phrases for a student to study from the provided \
        class notes. Prefer dictionary forms. Skip English-only lines, headers, and dates.

        Respond ONLY with a JSON array (no markdown fences) of objects with keys:
        "korean" (the Korean word/phrase),
        "english" (concise English meaning),
        "reading" (romanization, may be empty),
        "example" (a short Korean example sentence if present in the notes, else empty).
        Return at most 40 items. If there is no Korean vocabulary, return [].
        """
        let raw = try await quickComplete(system: system, user: String(notes.prefix(12_000)))
        return try Self.decodeVocab(raw)
    }

    /// Distills raw lesson notes into a compact "study memory" — the key vocab,
    /// grammar points, and themes needed to drive practice — so the full note
    /// text never has to be sent to the model again. Uses the cheap/fast model.
    ///
    /// The model returns JSON, which we validate and then render into the stable
    /// plain-text format the rest of the app reads. We retry if vocab comes back
    /// empty rather than storing a memory with no words to practice.
    func distillNotes(_ notes: String) async throws -> String {
        let system = """
        You are a Korean teaching assistant. Read the class notes and distill them \
        into a STUDY MEMORY for practice.

        Text wrapped in **double asterisks** was BOLD in the notes (high priority — \
        capture it, especially the key grammar structure). But bold is a hint, NOT a \
        filter: also include the lesson's other important vocabulary and grammar \
        even when it wasn't bolded. Never include the ** markers in your output.

        Respond ONLY with a JSON object (no markdown fences) with EXACTLY these \
        keys, ALL required:
        "keyStructure": string — the single most important grammar structure this \
        lesson teaches, as "pattern — one-line explanation" with a short Korean \
        example if present. Empty string "" if the lesson has no clear structure.
        "vocab": array of strings, each "한국어 — English meaning" (add a reading if \
        helpful). Include EVERY useful word or phrase the lesson introduces — aim \
        for 15-30, more when the lesson is vocab-heavy. This MUST NOT be empty when \
        the notes contain Korean words.
        "grammar": array of strings, each "pattern — one-line explanation", for the \
        other key grammar/particles beyond keyStructure.
        "themes": array of 3-6 short conversation topics or scenarios (noun \
        phrases, e.g. "ordering at a café", "asking prices").

        Keep Korean in Korean. If the notes contain no Korean at all, return every \
        key empty.
        """
        let input = String(notes.prefix(12_000))
        var last: DistilledMemory?
        for _ in 0..<3 {
            let raw = try await quickComplete(system: system, user: input, temperature: 0.2, cloudOnly: true)
            guard let parsed = LLMJSON.decode(DistilledMemory.self, from: raw) else { continue }
            last = parsed
            // Accept as soon as we have real vocab; otherwise retry (a fresh sample
            // usually recovers the dropped list).
            if !(parsed.vocab ?? []).isEmpty { return StudyMemory.render(parsed) }
        }
        // No vocab after retries: render what we have, or signal an empty note.
        if let last, last.hasContent { return StudyMemory.render(last) }
        return "(no Korean content)"
    }

    /// Grades a translation attempt. `direction` describes which way to translate.
    func gradeTranslation(
        prompt: String,
        answer: String,
        direction: TranslationDirection
    ) async throws -> TranslationFeedback {
        let system = """
        You are a precise but encouraging Korean tutor grading a translation exercise. \
        The student is translating \(direction.instruction).

        Respond ONLY with JSON (no markdown fences) with keys:
        "score" (integer 0-100),
        "verdict" (one of "correct", "close", "incorrect"),
        "corrected" (the most natural correct translation),
        "feedback" (2-4 sentences: what was right, what to fix, and why; mention grammar/particles naturally).
        Be fair: accept natural variations and synonyms.
        """
        let user = """
        SOURCE (\(direction.sourceLabel)): \(prompt)
        STUDENT ANSWER (\(direction.targetLabel)): \(answer)
        """
        let raw = try await quickComplete(system: system, user: user)
        return try Self.decodeFeedback(raw)
    }

    /// Topics rotated through to keep generated sentences varied.
    private static let translationTopics = [
        "food and cooking", "weather and seasons", "family and friends",
        "school or work", "hobbies and free time", "shopping and money",
        "travel and directions", "daily routines", "health and the body",
        "technology and phones", "feelings and opinions", "nature and animals",
        "time and schedules", "home and furniture", "clothing", "sports and exercise",
        "music and movies", "the city and transportation", "plans and appointments",
    ]

    /// Sentence shapes rotated through so prompts aren't all simple statements.
    private static let translationStructures = [
        "a simple statement", "a question", "a negative sentence",
        "a sentence in the past tense", "a sentence about a future plan",
        "a sentence with a time expression", "a sentence with a location",
        "a sentence expressing a want or preference",
        "a sentence giving a reason ('because…')",
        "a compound sentence joining two related ideas",
    ]

    /// Generates a sentence to translate, optionally themed around the user's notes.
    /// `avoid` lists recently shown sentences the model should not repeat.
    func generateTranslationPrompt(
        direction: TranslationDirection,
        difficulty: String,
        context: String?,
        avoid: [String] = []
    ) async throws -> String {
        var system = """
        You generate single sentences for a Korean translation exercise. \
        Difficulty: \(difficulty). Output ONLY the sentence to be translated, \
        with no quotes, labels, or extra text. Make every sentence fresh and \
        distinct: vary the subject, verb, vocabulary, tense, and phrasing, and \
        avoid clichéd textbook sentences.
        """
        if direction == .enToKo {
            system += " Output an English sentence for the student to translate into Korean."
        } else {
            system += " Output a Korean sentence for the student to translate into English."
        }

        let topic = Self.translationTopics.randomElement() ?? "everyday life"
        let structure = Self.translationStructures.randomElement() ?? "a simple statement"
        var user: String
        if let context, !context.isEmpty {
            user = "Base the vocabulary and themes on these class notes:\n\(String(context.prefix(4000)))"
        } else {
            user = "Use common everyday vocabulary appropriate to the difficulty."
        }
        user += "\n\nFor this one, write \(structure) about \(topic)."
        if !avoid.isEmpty {
            let list = avoid.suffix(8).map { "- \($0)" }.joined(separator: "\n")
            user += "\n\nDo NOT repeat or closely resemble any of these recent sentences:\n\(list)"
        }
        return try await quickComplete(system: system, user: user, temperature: 0.9)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Generates a translation sentence for TARGETED lesson review: every sentence
    /// is built from the lesson's own vocabulary and grammar, so self-study after a
    /// lesson exercises exactly what was taught rather than random textbook fare.
    /// `memory` carries the lesson's distilled study memory (grammar + structure
    /// for natural phrasing); `targetVocab` are the specific lesson entries to weave
    /// in this round — the caller rotates through the full list for coverage.
    /// `avoid` lists recent sentences the model should not repeat.
    func generateVocabReviewPrompt(
        direction: TranslationDirection,
        difficulty: String,
        memory: String,
        targetVocab: [String],
        avoid: [String] = []
    ) async throws -> String {
        var system = """
        You generate single sentences for a Korean translation exercise that reviews \
        one specific lesson. Difficulty: \(difficulty). Build every sentence out of \
        the lesson's OWN vocabulary and grammar so the student practices exactly what \
        they studied. Output ONLY the sentence to be translated, with no quotes, \
        labels, romanization, or extra text. Keep each sentence fresh and distinct.
        """
        if direction == .enToKo {
            system += " Output an English sentence for the student to translate into Korean."
        } else {
            system += " Output a Korean sentence for the student to translate into English."
        }

        var user = "LESSON — draw vocabulary and grammar from this:\n\(String(memory.prefix(4000)))"
        if !targetVocab.isEmpty {
            let list = targetVocab.map { "- \($0)" }.joined(separator: "\n")
            user += "\n\nBuild THIS sentence around these lesson words (use as many as fit naturally):\n\(list)"
        }
        if !avoid.isEmpty {
            let recent = avoid.suffix(8).map { "- \($0)" }.joined(separator: "\n")
            user += "\n\nDo NOT repeat or closely resemble any of these recent sentences:\n\(recent)"
        }
        return try await quickComplete(system: system, user: user, temperature: 0.8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A quick "cheat" translation of the prompt sentence into the target
    /// language — used by Translate practice to peek at a suggested answer when
    /// stuck. Uses the cheap/fast model.
    func translationHint(
        for sentence: String,
        direction: TranslationDirection
    ) async throws -> String {
        let system = """
        You translate a single sentence \(direction.instruction) for a learner who \
        wants to peek at a suggested answer. Output ONLY the natural \
        \(direction.targetLabel) translation — no quotes, labels, romanization, or \
        extra text.
        """
        return try await quickComplete(system: system, user: sentence, temperature: 0.3)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Looks up a single Korean word as it appears in a sentence and returns its
    /// dictionary/root form plus a definition — context-aware, so a conjugated verb
    /// resolves to its 다-form and a noun+particle resolves to the bare noun. Uses
    /// the cheap/fast model.
    func defineWord(_ word: String, in sentence: String) async throws -> WordDefinition {
        let system = """
        You are a Korean dictionary for an English-speaking learner. The learner \
        tapped a single Korean word as it appears in a sentence. Explain that word's \
        ROOT / DICTIONARY form — never the surface (inflected) form.

        - Conjugated verb or adjective → the dictionary form ending in 다 \
        (e.g. 먹었어요 → 먹다, 예뻐요 → 예쁘다).
        - Noun with an attached particle → the bare noun, and name the particle in \
        the note (e.g. 밥을 → 밥, note: object particle 을).
        - Give the definition of that dictionary form's meaning in THIS context \
        (pick the right sense for the sentence).

        Respond ONLY with JSON (no markdown fences) with these keys, all required:
        "word": the tapped surface word, cleaned of punctuation,
        "dictionaryForm": the root / dictionary form,
        "reading": romanization of the dictionary form (may be empty),
        "partOfSpeech": short English part of speech (e.g. "verb", "noun", "particle", "adjective", "adverb"),
        "meaning": a concise English definition of the root meaning that fits this context,
        "note": one short English note on how it is used here — tense, politeness, \
        attached particle, or nuance. Empty "" if there is nothing useful to add.\(wantsHanja ? Self.hanjaKeys : "")
        """
        let user = """
        SENTENCE: \(sentence)
        TAPPED WORD: \(word)
        """
        let raw = try await quickComplete(system: system, user: user, temperature: 0.2)
        var def = try Self.decodeDefinition(raw)
        // A well-formed but empty object (wrong shape that still decoded) is a miss.
        guard !def.dictionaryForm.isEmpty || !def.meaning.isEmpty else {
            throw LLMError.badResponse("Empty definition for \(word)")
        }
        if wantsHanja, let hanja = def.hanja {
            let root = def.dictionaryForm.isEmpty ? word : def.dictionaryForm
            let readings = Dictionary(def.characters.map { ($0.hanja, $0.reading) }, uniquingKeysWith: { a, _ in a })
            def.hanja = Hanja.align(korean: root, hanja: hanja, readings: readings)
        } else {
            def.hanja = nil
            def.characters = []
        }
        return def
    }

    /// Whether to ask for hanja: only in Hanja mode, and only of a cloud model —
    /// the small on-device one gets characters wrong more often than right.
    private var wantsHanja: Bool { HanjaMode.isEnabled && readiness == .ready }

    /// The extra keys `defineWord` asks for in Hanja mode.
    private static let hanjaKeys = """
    ,
    "hanja": the dictionary form written with each Sino-Korean syllable replaced by its \
    hanja and native Korean syllables left in Hangul, so it has exactly as many characters \
    (학교 → 學校, 선생님 → 先生님, 공부하다 → 工夫하다). Use the hanja for THIS meaning \
    (학 in 학교 is 學, not 鶴). "" for native Korean words, loanwords, or if you are not sure,
    "characters": for each distinct hanja in "hanja", an object with "hanja" (the character), \
    "reading" (its Korean reading, e.g. 학), "meaning" (its Korean gloss word, the 훈, e.g. 배울) \
    and "english" (a 1–3 word English gloss, e.g. "learn, study"); [] when there is no hanja.
    """

    /// Looks up the hanja for a batch of words (Hanja mode's background fill
    /// for cards). Returns one annotation per word the model answered, with
    /// `hanja` as the model wrote it — check it with `Hanja.align` before use.
    func annotateHanja(_ words: [String]) async throws -> [HanjaAnnotation] {
        guard !words.isEmpty else { return [] }
        let system = """
        You are a Korean lexicographer. For each Korean word or phrase, give its hanja (漢字).

        - Write the whole item with each Sino-Korean syllable replaced by its hanja and every \
        native Korean syllable left in Hangul, so it has exactly as many characters as the \
        Korean (학교 → 學校, 선생님 → 先生님, 공부하다 → 工夫하다).
        - Use the hanja for the item's usual meaning (학 in 학교 is 學, not 鶴).
        - Native Korean words and loanwords have no hanja: use "".
        - Never guess. If you are not sure, use "".

        Respond ONLY with a JSON array (no markdown fences), one object per input line, in \
        the same order, with keys:
        "word": the Korean exactly as given,
        "hanja": the item written with hanja as above, or "",
        "characters": for each distinct hanja used, an object with "hanja" (the character), \
        "reading" (its Korean reading, e.g. 학), "meaning" (its Korean gloss word, the 훈, \
        e.g. 배울) and "english" (a 1–3 word English gloss, e.g. "learn, study").
        """
        let raw = try await quickComplete(system: system, user: words.joined(separator: "\n"), temperature: 0.1, cloudOnly: true)
        var annotations = HanjaAnnotation.decodeBatch(raw)
        guard !annotations.isEmpty else {
            throw LLMError.badResponse("Could not parse hanja JSON.\n\(String(raw.prefix(400)))")
        }
        // Match replies to the words asked: by echo, else by position.
        let byPosition = annotations.count == words.count
        for i in annotations.indices {
            if !words.contains(annotations[i].word), byPosition { annotations[i].word = words[i] }
        }
        return annotations.filter { words.contains($0.word) }
    }

    /// Generates a batch of sentence pairs for the **offline practice bank** in a
    /// single request (far cheaper than one call per sentence). Each comes with
    /// its reference translation, accepted alternates and a short note, so the
    /// app can check answers locally with no connection.
    func generateSentencePack(
        count: Int,
        difficulty: String,
        context: String?,
        avoid: [String] = []
    ) async throws -> [GeneratedSentence] {
        let system = """
        You write practice sentences for a Korean learner to translate between \
        English and Korean. Difficulty: \(difficulty). Produce \(count) DISTINCT \
        sentences that vary subject, verb, tense and sentence type (statements, \
        questions, negatives, requests). Use natural, polite everyday Korean \
        (해요체 unless the lesson teaches otherwise).

        Respond ONLY with a JSON array (no markdown fences) of objects with keys:
        "korean": the Korean sentence,
        "english": its natural English translation,
        "alternates": array of 0-3 OTHER natural Korean ways to say the same thing \
        (different politeness level, word order, or a common synonym),
        "note": one short English note on the key grammar or word choice.
        """
        var user: String
        if let context, !context.isEmpty {
            user = "Build every sentence from this lesson's vocabulary and grammar:\n\(String(context.prefix(4000)))"
        } else {
            user = "Use common everyday and travel vocabulary appropriate to the difficulty."
        }
        if !avoid.isEmpty {
            let list = avoid.suffix(25).map { "- \($0)" }.joined(separator: "\n")
            user += "\n\nDo NOT repeat or closely resemble any of these existing sentences:\n\(list)"
        }
        let raw = try await quickComplete(system: system, user: user, temperature: 0.9, cloudOnly: true)
        let batch = GeneratedSentence.decodeBatch(raw)
        guard !batch.isEmpty else {
            throw LLMError.badResponse("Could not parse practice sentences.\n\(String(raw.prefix(300)))")
        }
        return batch
    }

    // MARK: - JSON decoding helpers

    /// Kept as the documented entry point for fence-stripping; the parsing
    /// itself lives in `LLMJSON` (Core) so it can be unit-tested.
    static func stripFences(_ s: String) -> String { LLMJSON.stripFences(s) }

    static func decodeVocab(_ raw: String) throws -> [ExtractedVocab] {
        guard let vocab = LLMJSON.decode([ExtractedVocab].self, from: raw) else {
            throw LLMError.badResponse("Could not parse vocab JSON.\n\(String(raw.prefix(400)))")
        }
        return vocab.filter { !$0.korean.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    static func decodeFeedback(_ raw: String) throws -> TranslationFeedback {
        guard let feedback = LLMJSON.decode(TranslationFeedback.self, from: raw) else {
            throw LLMError.badResponse("Could not parse feedback JSON.\n\(String(raw.prefix(400)))")
        }
        return feedback
    }

    static func decodeDefinition(_ raw: String) throws -> WordDefinition {
        guard let definition = LLMJSON.decode(WordDefinition.self, from: raw) else {
            throw LLMError.badResponse("Could not parse definition JSON.\n\(String(raw.prefix(400)))")
        }
        return definition
    }
}
