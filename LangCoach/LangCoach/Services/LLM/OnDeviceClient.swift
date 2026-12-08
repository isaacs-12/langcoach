import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's on-device language model (Apple Intelligence; iOS/macOS 26+ on
/// supported hardware). It runs with no network at all, which is what lets the
/// AI coach keep working — at reduced quality — while offline.
enum OnDeviceModel {
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return supportsKorean }
        }
        #endif
        return false
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, macOS 26.0, *)
    private static var supportsKorean: Bool {
        SystemLanguageModel.default.supportedLanguages.contains { $0.languageCode?.identifier == "ko" }
    }
    #endif

    /// Why the model can't be used, phrased for Settings. Nil when it's available.
    static var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return supportsKorean ? nil : "Apple Intelligence on this device doesn't support Korean."
            case .unavailable(let reason):
                switch reason {
                case .deviceNotEligible:
                    return "This device doesn't support Apple Intelligence."
                case .appleIntelligenceNotEnabled:
                    return "Turn on Apple Intelligence in system Settings to use on-device AI."
                case .modelNotReady:
                    return "The on-device model is still downloading. Keep the device on Wi-Fi and try again later."
                @unknown default:
                    return "The on-device model isn't available right now."
                }
            @unknown default:
                return "The on-device model isn't available right now."
            }
        }
        #endif
        return "Requires iOS 26 / macOS 26 or later with Apple Intelligence."
    }
}

struct OnDeviceClient: LLMClient {
    /// The on-device model has a small context window (a few thousand tokens,
    /// and Korean is token-dense), so prompts are trimmed to fit: the system
    /// prompt is capped and only the most recent turns are kept.
    private static let maxSystemCharacters = 3_000
    private static let maxTurns = 6
    private static let maxTurnCharacters = 400

    func send(system: String, messages: [ChatMessage], temperature: Double?) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            guard OnDeviceModel.isAvailable else {
                throw LLMError.onDeviceUnavailable(OnDeviceModel.unavailableReason ?? "unavailable")
            }
            do {
                return try await respond(system: system, messages: messages, temperature: temperature, scale: 1)
            } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
                // Korean is token-dense; retry once with much less context.
                do {
                    return try await respond(system: system, messages: messages, temperature: temperature, scale: 0.5)
                } catch {
                    throw Self.map(error)
                }
            } catch {
                throw Self.map(error)
            }
        }
        #endif
        throw LLMError.onDeviceUnavailable(OnDeviceModel.unavailableReason ?? "unavailable")
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, macOS 26.0, *)
    private func respond(system: String, messages: [ChatMessage], temperature: Double?,
                         scale: Double) async throws -> String {
        // Translation and grading are content transformations; the permissive
        // guardrails avoid false refusals on ordinary study sentences.
        let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
        let systemLimit = Int(Double(Self.maxSystemCharacters) * scale)
        let session = LanguageModelSession(model: model, instructions: String(system.prefix(systemLimit)))
        let options = GenerationOptions(temperature: temperature, maximumResponseTokens: 700)
        let response = try await session.respond(to: Self.prompt(from: messages, scale: scale), options: options)
        return response.content
    }

    /// Turns FoundationModels errors into messages that say what to do instead.
    @available(iOS 26.0, macOS 26.0, *)
    static func map(_ error: Error) -> Error {
        if error is LLMError { return error }
        guard let generation = error as? LanguageModelSession.GenerationError else {
            return LLMError.onDeviceUnavailable(error.localizedDescription)
        }
        switch generation {
        case .exceededContextWindowSize:
            return LLMError.onDeviceUnavailable("that's too much text for the on-device model. Try a shorter note, or a cloud option in Settings.")
        case .guardrailViolation, .refusal:
            return LLMError.onDeviceUnavailable("the on-device model declined this request. Try rephrasing, or a cloud option in Settings.")
        case .unsupportedLanguageOrLocale:
            return LLMError.onDeviceUnavailable("the on-device model doesn't support Korean on this device.")
        case .assetsUnavailable:
            return LLMError.onDeviceUnavailable("the on-device model isn't ready yet. Try again in a few minutes.")
        case .rateLimited, .concurrentRequests:
            return LLMError.onDeviceUnavailable("the on-device model is busy. Try again in a moment.")
        default:
            return LLMError.onDeviceUnavailable(generation.localizedDescription)
        }
    }
    #endif

    /// A fresh session is used per request (so nothing accumulates toward the
    /// context limit), with recent history folded into the prompt as a transcript.
    /// `scale` < 1 shrinks the transcript for a retry after a context overflow.
    static func prompt(from messages: [ChatMessage], scale: Double = 1) -> String {
        guard messages.count > 1 else {
            let only = messages.last?.content ?? ""
            return scale < 1 ? String(only.prefix(Int(4_000 * scale))) : only
        }
        let turnLimit = Int(Double(maxTurnCharacters) * scale)
        let recent = messages.suffix(max(2, Int(Double(maxTurns) * scale)))
        let transcript = recent.dropLast().map { message in
            let speaker = message.role == .assistant ? "Coach" : "Student"
            return "\(speaker): \(String(message.content.prefix(turnLimit)))"
        }.joined(separator: "\n")
        let latest = String((recent.last?.content ?? "").prefix(turnLimit))
        return """
        Conversation so far:
        \(transcript)

        Student's new message: \(latest)
        """
    }
}
