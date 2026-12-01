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
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    /// Why the model can't be used, phrased for Settings. Nil when it's available.
    static var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return nil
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
            let session = LanguageModelSession(instructions: String(system.prefix(Self.maxSystemCharacters)))
            let options = GenerationOptions(temperature: temperature, maximumResponseTokens: 700)
            do {
                let response = try await session.respond(to: Self.prompt(from: messages), options: options)
                return response.content
            } catch let error as LLMError {
                throw error
            } catch {
                throw LLMError.onDeviceUnavailable(error.localizedDescription)
            }
        }
        #endif
        throw LLMError.onDeviceUnavailable(OnDeviceModel.unavailableReason ?? "unavailable")
    }

    /// A fresh session is used per request (so nothing accumulates toward the
    /// context limit), with recent history folded into the prompt as a transcript.
    static func prompt(from messages: [ChatMessage]) -> String {
        guard messages.count > 1 else { return messages.last?.content ?? "" }
        let recent = messages.suffix(maxTurns)
        let transcript = recent.dropLast().map { message in
            let speaker = message.role == .assistant ? "Coach" : "Student"
            return "\(speaker): \(String(message.content.prefix(maxTurnCharacters)))"
        }.joined(separator: "\n")
        let latest = String((recent.last?.content ?? "").prefix(maxTurnCharacters))
        return """
        Conversation so far:
        \(transcript)

        Student's new message: \(latest)
        """
    }
}
