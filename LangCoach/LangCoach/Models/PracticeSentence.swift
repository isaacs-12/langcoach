import Foundation
import SwiftData

/// One sentence pair in the **offline practice bank**: generated (or graded)
/// while online, stored on-device, and synced, so translation practice keeps
/// working with no connection — the answer is checked locally against
/// `acceptedKorean` / `english`.
@Model
final class PracticeSentence {
    var korean: String = ""
    var english: String = ""
    /// Other accepted Korean phrasings, newline-separated. (A plain string
    /// rather than an array keeps the CloudKit schema trivial.)
    var alternatesText: String = ""
    /// One-line grammar/usage note shown after answering.
    var note: String = ""
    /// "easy" | "medium" | "hard" — matches `TranslateView.Difficulty`.
    var difficulty: String = "easy"
    var createdAt: Date = Date()

    // Practice history, for rotating through the bank.
    var timesSeen: Int = 0
    var lastSeen: Date? = nil
    /// Score (0–100) from the most recent attempt, or -1 if never attempted.
    var lastScore: Int = -1

    /// The lesson this sentence was generated from, if any.
    var document: StudyDocument? = nil

    init(korean: String, english: String, alternates: [String] = [], note: String = "",
         difficulty: String = "easy", document: StudyDocument? = nil) {
        self.korean = korean
        self.english = english
        self.alternatesText = alternates.joined(separator: "\n")
        self.note = note
        self.difficulty = difficulty
        self.document = document
    }

    var acceptedKorean: [String] {
        [korean] + alternatesText.split(separator: "\n").map(String.init)
    }

    func recordAttempt(score: Int, now: Date = .now) {
        timesSeen += 1
        lastSeen = now
        lastScore = score
    }
}

extension PracticeSentence {
    /// Orders a bank for practice: never-seen first, then weakest and
    /// longest-ago, so the same few sentences don't keep coming up.
    static func practiceOrder(_ sentences: [PracticeSentence]) -> [PracticeSentence] {
        sentences.shuffled().sorted { a, b in
            if (a.timesSeen == 0) != (b.timesSeen == 0) { return a.timesSeen == 0 }
            if a.lastScore != b.lastScore { return a.lastScore < b.lastScore }
            return (a.lastSeen ?? .distantPast) < (b.lastSeen ?? .distantPast)
        }
    }
}
