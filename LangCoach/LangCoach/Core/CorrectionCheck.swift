import Foundation

/// Decides whether a model's correction of a student's Korean is worth showing.
/// Small models often "correct" a sentence by only re-spacing it, or answer the
/// message instead of fixing it; neither should be shown as a correction.
enum CorrectionCheck {
    /// True when `corrected` changes the words themselves (not just spacing or
    /// punctuation) and is still recognisably the same message.
    static func isRealFix(original: String, corrected: String) -> Bool {
        let a = AnswerChecker.normalize(original, language: .korean)
        let b = AnswerChecker.normalize(corrected, language: .korean)
        guard !a.isEmpty, !b.isEmpty, a != b else { return false }
        // A rewrite of very different length is a reply or a new sentence, not a fix.
        return abs(a.count - b.count) <= max(4, a.count / 2)
    }

    /// Whether `text` contains any Hangul worth checking.
    static func containsHangul(_ text: String) -> Bool {
        text.unicodeScalars.contains { Hangul.isSyllable($0) }
    }
}
