import AVFoundation
import Foundation
import Observation

/// Speaks Korean aloud with the system's on-device voices — it works offline,
/// which is what makes listening drills possible with no connection.
///
/// Conversation practice remains text-based ("texting"); speech is for hearing
/// cards, phrases and numbers.
@MainActor
@Observable
final class Speaker {
    static let shared = Speaker()

    /// 0 (slowest) … 1 (fastest); AVSpeech's "default" rate is 0.5.
    var rate: Double {
        didSet { UserDefaults.standard.set(rate, forKey: Self.rateKey) }
    }

    private static let rateKey = "speech.rate"
    private let synthesizer = AVSpeechSynthesizer()
    private var didConfigureSession = false

    private init() {
        let stored = UserDefaults.standard.object(forKey: Self.rateKey) as? Double
        rate = stored ?? 0.44
    }

    /// The best installed Korean voice (enhanced/premium if the user downloaded
    /// one). Enumerating voices is slow, so the result is remembered briefly —
    /// long enough for a screen of rows, short enough to notice a new download.
    private var voice: AVSpeechSynthesisVoice? {
        if let cachedAt, Date().timeIntervalSince(cachedAt) < 60 { return cachedVoice }
        cachedVoice = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("ko") }
            .max { $0.quality.rawValue < $1.quality.rawValue }
            ?? AVSpeechSynthesisVoice(language: "ko-KR")
        cachedAt = Date()
        return cachedVoice
    }

    @ObservationIgnored private var cachedVoice: AVSpeechSynthesisVoice?
    @ObservationIgnored private var cachedAt: Date?

    var hasKoreanVoice: Bool { voice != nil }

    func speak(_ text: String, slow: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        configureSessionIfNeeded()
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = voice
        utterance.rate = Float(slow ? max(0.2, rate - 0.14) : rate)
        synthesizer.speak(utterance)
    }

    func stop() {
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
    }

    private func configureSessionIfNeeded() {
        #if os(iOS)
        guard !didConfigureSession else { return }
        didConfigureSession = true
        // `.playback` so study audio is heard even with the ring switch on silent.
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)
        #endif
    }
}
