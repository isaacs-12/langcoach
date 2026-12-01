import Foundation

/// A flashcard reduced to what a drill needs, detached from persistence so
/// sessions can be generated and tested as plain values.
struct DrillCard: Hashable, Sendable {
    var id: String
    var korean: String
    var english: String
    var reading: String = ""
    var example: String = ""
}

enum DrillKind: String, CaseIterable, Identifiable, Sendable {
    /// See Korean, pick the English meaning.
    case meaningChoice
    /// See English, pick the Korean.
    case koreanChoice
    /// Hear Korean (text-to-speech), pick the English meaning.
    case listening
    /// See English, type the Korean.
    case typing

    var id: String { rawValue }

    var label: String {
        switch self {
        case .meaningChoice: return "Korean → meaning"
        case .koreanChoice: return "Meaning → Korean"
        case .listening: return "Listening"
        case .typing: return "Type it"
        }
    }

    var symbol: String {
        switch self {
        case .meaningChoice: return "text.magnifyingglass"
        case .koreanChoice: return "character.bubble"
        case .listening: return "ear"
        case .typing: return "keyboard"
        }
    }

    var isMultipleChoice: Bool { self != .typing }
}

struct DrillQuestion: Identifiable, Equatable, Sendable {
    var id: Int
    var kind: DrillKind
    var card: DrillCard
    /// Answer options for multiple-choice kinds (empty for typing).
    var choices: [String] = []
    /// Index of the right answer within `choices`.
    var correctIndex: Int = 0

    /// What is shown (or spoken, for listening) as the question.
    var prompt: String {
        switch kind {
        case .meaningChoice, .listening: return card.korean
        case .koreanChoice, .typing: return card.english
        }
    }

    var correctAnswer: String {
        switch kind {
        case .meaningChoice, .listening: return card.english
        case .koreanChoice, .typing: return card.korean
        }
    }
}

/// Builds quiz sessions from the learner's own cards — no AI, no network.
enum DrillEngine {
    static let choiceCount = 4

    /// - Parameters:
    ///   - cards: what to quiz, in priority order (the caller decides: due first, etc.).
    ///   - pool: where wrong answers are drawn from (usually every card the user has).
    ///   - kinds: allowed question types; multiple-choice kinds need at least two
    ///     distinct answers in the pool and silently fall back to typing otherwise.
    static func makeSession<G: RandomNumberGenerator>(
        cards: [DrillCard],
        pool: [DrillCard],
        kinds: [DrillKind],
        count: Int,
        using rng: inout G
    ) -> [DrillQuestion] {
        let kinds = kinds.isEmpty ? [DrillKind.meaningChoice] : kinds
        var questions: [DrillQuestion] = []
        for (index, card) in cards.prefix(max(0, count)).enumerated() {
            var kind = kinds.randomElement(using: &rng)!
            var choices: [String] = []
            var correctIndex = 0
            if kind.isMultipleChoice {
                let answer = kind == .koreanChoice ? card.korean : card.english
                let wrong = distractors(for: card, answer: answer, korean: kind == .koreanChoice,
                                        pool: pool, using: &rng)
                if wrong.isEmpty {
                    kind = .typing
                } else {
                    choices = (wrong + [answer]).shuffled(using: &rng)
                    correctIndex = choices.firstIndex(of: answer) ?? 0
                }
            }
            questions.append(DrillQuestion(id: index, kind: kind, card: card,
                                           choices: choices, correctIndex: correctIndex))
        }
        return questions
    }

    /// Up to three wrong answers, distinct from the right one and from each
    /// other, biased toward similar length so the right answer doesn't stand out.
    private static func distractors<G: RandomNumberGenerator>(
        for card: DrillCard, answer: String, korean: Bool, pool: [DrillCard], using rng: inout G
    ) -> [String] {
        let normalizedAnswer = fold(answer)
        var seen: Set<String> = [normalizedAnswer]
        var candidates: [String] = []
        for other in pool.shuffled(using: &rng) where other.id != card.id {
            let text = korean ? other.korean : other.english
            let key = fold(text)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            candidates.append(text)
        }
        let target = answer.count
        let ranked = candidates.enumerated().sorted { a, b in
            let da = abs(a.element.count - target), db = abs(b.element.count - target)
            return da == db ? a.offset < b.offset : da < db
        }
        // Take from the closest-length half at random so sessions vary.
        let shortlist = ranked.prefix(max(choiceCount - 1, ranked.count / 2)).map(\.element)
        return Array(shortlist.shuffled(using: &rng).prefix(choiceCount - 1))
    }

    private static func fold(_ s: String) -> String {
        s.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Orders cards for a drill: overdue first, then never-seen, then the rest,
    /// shuffled within each band so repeated sessions differ.
    static func prioritize<G: RandomNumberGenerator>(
        _ cards: [(card: DrillCard, due: Date, isNew: Bool)], now: Date, using rng: inout G
    ) -> [DrillCard] {
        let due = cards.filter { !$0.isNew && $0.due <= now }.shuffled(using: &rng)
        let fresh = cards.filter { $0.isNew }.shuffled(using: &rng)
        let later = cards.filter { !$0.isNew && $0.due > now }.shuffled(using: &rng)
        return (due + fresh + later).map(\.card)
    }
}

/// Day-level study activity → streaks.
enum StudyStreak {
    /// Stable, timezone-aware key for a calendar day ("2026-12-01").
    static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Consecutive active days ending today — or yesterday, so a streak isn't
    /// shown as broken before the learner has had a chance to study today.
    static func current(activeDays: Set<String>, today: Date = Date(), calendar: Calendar = .current) -> Int {
        var day = today
        if !activeDays.contains(dayKey(for: day, calendar: calendar)) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day) else { return 0 }
            day = yesterday
        }
        var streak = 0
        while activeDays.contains(dayKey(for: day, calendar: calendar)) {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return streak
    }
}
