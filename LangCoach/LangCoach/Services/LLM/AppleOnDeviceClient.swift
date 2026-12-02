import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's on-device model (Apple Intelligence, macOS 26+ / iOS 26+). Free,
/// private, and needs no key — but it's a small (~3B) model with a ~4k-token
/// context window shared by instructions, prompt, and output, so inputs are
/// trimmed to fit.
///
/// This namespace compiles on every OS; the model itself is only reachable on
/// macOS 26+ (Apple silicon) or iOS 26+ (iPhone 15 Pro and newer) with Apple
/// Intelligence enabled.
enum AppleOnDevice {
    static let modelID = "apple-on-device"

    static var isAvailable: Bool { unavailableReason == nil }

    /// Nil when the model is ready to use; otherwise a user-facing reason.
    static var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            let model = SystemLanguageModel.default
            switch model.availability {
            case .available:
                let korean = model.supportedLanguages.contains { $0.languageCode?.identifier == "ko" }
                return korean ? nil : "This \(Platform.deviceName)'s Apple Intelligence doesn't support Korean."
            case .unavailable(.deviceNotEligible):
                #if os(macOS)
                return "This Mac doesn't support Apple Intelligence (it needs Apple silicon)."
                #else
                return "This iPhone doesn't support Apple Intelligence (it needs iPhone 15 Pro or newer)."
                #endif
            case .unavailable(.appleIntelligenceNotEnabled):
                #if os(macOS)
                return "Turn on Apple Intelligence in System Settings → Apple Intelligence & Siri."
                #else
                return "Turn on Apple Intelligence in Settings → Apple Intelligence & Siri."
                #endif
            case .unavailable(.modelNotReady):
                return "The on-device model is still downloading. Try again in a few minutes."
            case .unavailable:
                return "Apple Intelligence isn't available right now."
            }
        }
        #endif
        #if os(macOS)
        return "Needs macOS 26 or later on an Apple silicon Mac."
        #else
        return "Needs iOS 26 or later on iPhone 15 Pro or newer."
        #endif
    }


    static func makeClient() -> LLMClient? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *), isAvailable { return AppleOnDeviceClient() }
        #endif
        return nil
    }

    // MARK: - Context budgeting

    /// Rough token estimate: Hangul costs about one token per syllable, other
    /// text about one token per ~3.5 characters.
    static func estimateTokens(_ s: String) -> Int {
        var hangul = 0, other = 0
        for scalar in s.unicodeScalars {
            if (0xAC00...0xD7A3).contains(scalar.value) || (0x3130...0x318F).contains(scalar.value) {
                hangul += 1
            } else {
                other += 1
            }
        }
        return hangul + Int((Double(other) / 3.5).rounded(.up))
    }

    /// Drops the oldest history, then trims the newest message from the end,
    /// until the whole prompt fits `budget` estimated tokens.
    static func fit(system: String, messages: [ChatMessage], budget: Int) -> [ChatMessage] {
        var msgs = messages
        func total() -> Int { estimateTokens(system) + msgs.reduce(0) { $0 + estimateTokens($1.content) + 4 } }
        while total() > budget, msgs.count > 1 { msgs.removeFirst() }
        if total() > budget, var last = msgs.last {
            let room = max(200, budget - estimateTokens(system) - 8)
            // Characters ≈ tokens for Korean-heavy text, so trim by characters.
            last.content = String(last.content.prefix(room))
            msgs[msgs.count - 1] = last
        }
        return msgs
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, iOS 26.0, *)
struct AppleOnDeviceClient: LLMClient {
    /// Leaves roughly 1.3k of the 4k-token window for the reply.
    private static let inputBudget = 2_800

    func send(system: String, messages: [ChatMessage], temperature: Double?) async throws -> String {
        do {
            return try await respond(system: system, messages: messages, temperature: temperature,
                                     budget: Self.inputBudget)
        } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
            // Our estimate was optimistic for this text; retry with much less input.
            do {
                return try await respond(system: system, messages: messages, temperature: temperature,
                                         budget: Self.inputBudget / 2)
            } catch {
                throw Self.map(error)
            }
        } catch {
            throw Self.map(error)
        }
    }

    private func respond(system: String, messages: [ChatMessage], temperature: Double?,
                         budget: Int) async throws -> String {
        let fitted = AppleOnDevice.fit(system: system, messages: messages, budget: budget)
        // Translation and grading are content transformations; the permissive
        // guardrail mode avoids false positives on ordinary study sentences.
        let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
        let session = LanguageModelSession(model: model, instructions: system)
        let options = GenerationOptions(temperature: temperature ?? 0.7)
        let response = try await session.respond(to: Self.prompt(from: fitted), options: options)
        return response.content
    }

    /// A fresh session per call keeps the window clear; prior turns are folded
    /// into the prompt as a transcript.
    private static func prompt(from messages: [ChatMessage]) -> String {
        guard messages.count > 1 else { return messages.first?.content ?? "" }
        let history = messages.dropLast().map { m in
            (m.role == .assistant ? "You: " : "Student: ") + m.content
        }.joined(separator: "\n")
        return """
        Conversation so far:
        \(history)

        Student's latest message:
        \(messages.last?.content ?? "")
        """
    }

    private static func map(_ error: Error) -> Error {
        guard let gen = error as? LanguageModelSession.GenerationError else { return error }
        switch gen {
        case .exceededContextWindowSize:
            return LLMError.onDevice("That's too much text for the on-device model. Try a shorter note or a cloud provider.", retryable: false)
        case .guardrailViolation, .refusal:
            return LLMError.onDevice("The on-device model declined this request. Try rephrasing, or use a cloud provider.", retryable: false)
        case .unsupportedLanguageOrLocale:
            return LLMError.onDevice("The on-device model doesn't support this language on this \(Platform.deviceName).", retryable: false)
        case .assetsUnavailable:
            return LLMError.onDevice("The on-device model isn't ready yet. Try again in a few minutes.", retryable: false)
        case .rateLimited, .concurrentRequests:
            return LLMError.onDevice("The on-device model is busy. Try again in a moment.", retryable: true)
        default:
            return LLMError.onDevice("The on-device model failed: \(gen.localizedDescription)", retryable: false)
        }
    }
}
#endif
