import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Conversation practice on Apple's on-device model, which is small (~3B) and
/// much weaker in Korean than the cloud models. Asked to do everything at once
/// — texting persona, mistake checking and a five-field JSON answer — it
/// parrots the student and loops on stock phrases. So it gets its own path:
///
/// - a short brief instead of the cloud prompt (`ConversationView.onDeviceBrief`),
/// - the chat passed as a real multi-turn transcript, not folded into one prompt,
/// - guided generation (`@Generable`) for the reply, so there's no JSON to get wrong,
/// - correction as a separate, focused call, shown only when it changes words.
enum OnDeviceChat {
    static func turn(brief: String, messages: [ChatMessage]) async throws -> ConversationReply {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            guard OnDeviceModel.isAvailable else {
                throw LLMError.onDeviceUnavailable(OnDeviceModel.unavailableReason ?? "unavailable")
            }
            let reply = try await Engine.reply(brief: brief, messages: messages)
            var result = ConversationReply(reply: reply.reply, translation: reply.translation,
                                           hasErrors: false, correction: "", note: "")
            if let latest = messages.last, latest.role == .user,
               let fix = await Engine.correction(of: latest.content) {
                result.hasErrors = true
                result.correction = fix.corrected
                result.note = fix.note
            }
            return result
        }
        #endif
        throw LLMError.onDeviceUnavailable(OnDeviceModel.unavailableReason ?? "unavailable")
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, macOS 26.0, *)
@Generable
struct OnDeviceChatReply {
    @Guide(description: "Your next text message in natural, casual Korean only: one or two short sentences that respond to what the student just said and ask one simple question. No romanization.")
    var reply: String
    @Guide(description: "An English translation of your reply.")
    var translation: String
}

@available(iOS 26.0, macOS 26.0, *)
@Generable
struct OnDeviceCorrection {
    @Guide(description: "The student's message rewritten as natural, correct Korean, changing as little as possible. If it was already correct, copy it exactly.")
    var corrected: String
    @Guide(description: "One short English sentence explaining what was fixed, or an empty string if nothing was.")
    var note: String
}

@available(iOS 26.0, macOS 26.0, *)
private enum Engine {
    /// The window is ~4k tokens and Korean is token-dense: keep recent turns only.
    static let maxTurns = 8
    static let maxTurnCharacters = 300

    static func reply(brief: String, messages: [ChatMessage]) async throws -> OnDeviceChatReply {
        do {
            return try await respond(brief: brief, messages: messages, turns: maxTurns)
        } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
            do {
                return try await respond(brief: brief, messages: messages, turns: 2)
            } catch {
                throw OnDeviceClient.map(error)
            }
        } catch {
            throw OnDeviceClient.map(error)
        }
    }

    private static func respond(brief: String, messages: [ChatMessage], turns: Int) async throws -> OnDeviceChatReply {
        let (transcript, latest) = makeTranscript(brief: brief, messages: messages, turns: turns)
        let session = LanguageModelSession(transcript: transcript)
        let options = GenerationOptions(temperature: 0.8, maximumResponseTokens: 300)
        let response = try await session.respond(to: latest, generating: OnDeviceChatReply.self, options: options)
        return response.content
    }

    /// Instructions, then the earlier turns as prompt/response pairs, so the
    /// model sees a real back-and-forth. Returns the student's latest message
    /// separately: it's the prompt being answered.
    private static func makeTranscript(brief: String, messages: [ChatMessage], turns: Int) -> (Transcript, String) {
        // Merge consecutive same-role messages; the transcript must alternate.
        var merged: [ChatMessage] = []
        for message in messages.suffix(turns) where message.role != .system {
            let text = String(message.content.prefix(maxTurnCharacters))
            if let last = merged.last, last.role == message.role {
                merged[merged.count - 1].content += "\n" + text
            } else {
                merged.append(ChatMessage(role: message.role, content: text))
            }
        }
        var latest = "(Continue the conversation.)"
        if let last = merged.last, last.role == .user {
            latest = last.content
            merged.removeLast()
        }

        var entries: [Transcript.Entry] = [
            .instructions(Transcript.Instructions(segments: [text(brief)], toolDefinitions: [])),
        ]
        if merged.first?.role == .assistant {
            // The coach opened the chat; give its first message a prompt to answer.
            entries.append(.prompt(Transcript.Prompt(segments: [text("(Start the conversation.)")])))
        }
        for message in merged {
            if message.role == .user {
                entries.append(.prompt(Transcript.Prompt(segments: [text(message.content)])))
            } else {
                entries.append(.response(Transcript.Response(assetIDs: [], segments: [text(message.content)])))
            }
        }
        return (Transcript(entries: entries), latest)
    }

    private static func text(_ content: String) -> Transcript.Segment {
        .text(Transcript.TextSegment(content: content))
    }

    /// A focused check of one message. Best-effort: any failure means no correction.
    static func correction(of message: String) async -> (corrected: String, note: String)? {
        guard CorrectionCheck.containsHangul(message) else { return nil }
        let session = LanguageModelSession(
            model: SystemLanguageModel(guardrails: .permissiveContentTransformations),
            instructions: """
            You correct a Korean learner's text messages. Fix spelling, particles, \
            verb endings and word choice so the message reads as natural Korean, \
            keeping the student's meaning and casual tone. Change as little as \
            possible. If the message is already correct, return it unchanged.
            """
        )
        let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: 200)
        guard let response = try? await session.respond(
            to: "Student's message: \(message)", generating: OnDeviceCorrection.self, options: options
        ) else { return nil }
        let corrected = response.content.corrected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CorrectionCheck.isRealFix(original: message, corrected: corrected) else { return nil }
        return (corrected, response.content.note.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
#endif
