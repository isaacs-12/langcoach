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
    /// See Korean, type the English meaning.
    case writeMeaning
    /// Hear Korean, type what was said.
    case dictation

    var id: String { rawValue }

    var label: String {
        switch self {
        case .meaningChoice: return "Korean → meaning"
        case .koreanChoice: return "Meaning → Korean"
        case .listening: return "Listening"
        case .typing: return "Type the Korean"
        case .writeMeaning: return "Type the meaning"
        case .dictation: return "Spell what you hear"
        }
    }

    var symbol: String {
        switch self {
        case .meaningChoice: return "text.magnifyingglass"
        case .koreanChoice: return "character.bubble"
        case .listening: return "ear"
        case .typing: return "keyboard"
        case .writeMeaning: return "character.cursor.ibeam"
        case .dictation: return "waveform"
        }
    }

    var isMultipleChoice: Bool {
        switch self {
        case .meaningChoice, .koreanChoice, .listening: return true
        case .typing, .writeMeaning, .dictation: return false
        }
    }

    /// Whether the learner answers in Korean (otherwise in English).
    var answersInKorean: Bool {
        switch self {
        case .koreanChoice, .typing, .dictation: return true
        case .meaningChoice, .listening, .writeMeaning: return false
        }
    }

    /// Whether the prompt is spoken rather than shown.
    var isListening: Bool { self == .listening || self == .dictation }

    /// The written kind asking the same direction — what a multiple-choice
    /// question becomes when there aren't enough distinct wrong answers.
    var writtenEquivalent: DrillKind { answersInKorean ? .typing : .writeMeaning }
}

/// Which language the learner answers in — Quizlet's "answer with". Flashcards
/// show the other side first.
enum AnswerSide: String, CaseIterable, Identifiable, Sendable {
    case korean, english, both

    var id: String { rawValue }

    var label: String {
        switch self {
        case .korean: return "Korean"
        case .english: return "English"
        case .both: return "Both"
        }
    }

    /// Resolves to a concrete side; `.both` picks one at random.
    func answersInKorean<G: RandomNumberGenerator>(using rng: inout G) -> Bool {
        switch self {
        case .korean: return true
        case .english: return false
        case .both: return Bool.random(using: &rng)
        }
    }
}

/// The kinds of question a quiz can ask, each in either direction.
enum QuestionFormat: String, CaseIterable, Identifiable, Sendable {
    case multipleChoice, written, listening

    var id: String { rawValue }

    var label: String {
        switch self {
        case .multipleChoice: return "Multiple choice"
        case .written: return "Written"
        case .listening: return "Listening"
        }
    }

    var symbol: String {
        switch self {
        case .multipleChoice: return "list.bullet"
        case .written: return "keyboard"
        case .listening: return "ear"
        }
    }

    func kind(answerInKorean: Bool) -> DrillKind {
        switch self {
        case .multipleChoice: return answerInKorean ? .koreanChoice : .meaningChoice
        case .written: return answerInKorean ? .typing : .writeMeaning
        case .listening: return answerInKorean ? .dictation : .listening
        }
    }

    /// Every drill kind the chosen formats allow in the chosen direction(s).
    static func kinds(_ formats: Set<QuestionFormat>, answerIn side: AnswerSide) -> [DrillKind] {
        let directions = side == .both ? [true, false] : [side == .korean]
        return allCases.filter(formats.contains).flatMap { format in
            directions.map { format.kind(answerInKorean: $0) }
        }
    }
}

struct DrillQuestion: Identifiable, Equatable, Sendable {
    var id: Int
    var kind: DrillKind
    var card: DrillCard
    /// Answer options for multiple-choice kinds (empty for written ones).
    var choices: [String] = []
    /// Index of the right answer within `choices`.
    var correctIndex: Int = 0

    /// What is shown (or spoken, for listening kinds) as the question.
    var prompt: String { kind.answersInKorean && !kind.isListening ? card.english : card.korean }

    var correctAnswer: String { kind.answersInKorean ? card.korean : card.english }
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
        return cards.prefix(max(0, count)).enumerated().map { index, card in
            makeQuestion(id: index, card: card, kind: kinds.randomElement(using: &rng)!, pool: pool, using: &rng)
        }
    }

    /// One question about `card`. A multiple-choice kind becomes its written
    /// equivalent when the pool has no distinct wrong answers to offer.
    static func makeQuestion<G: RandomNumberGenerator>(
        id: Int, card: DrillCard, kind: DrillKind, pool: [DrillCard], using rng: inout G
    ) -> DrillQuestion {
        guard kind.isMultipleChoice else { return DrillQuestion(id: id, kind: kind, card: card) }
        let answer = kind.answersInKorean ? card.korean : card.english
        let wrong = distractors(for: card, answer: answer, korean: kind.answersInKorean, pool: pool, using: &rng)
        guard !wrong.isEmpty else { return DrillQuestion(id: id, kind: kind.writtenEquivalent, card: card) }
        let choices = (wrong + [answer]).shuffled(using: &rng)
        return DrillQuestion(id: id, kind: kind, card: card, choices: choices,
                             correctIndex: choices.firstIndex(of: answer) ?? 0)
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

/// Quizlet-style "Learn": each card is asked as multiple choice until it's
/// answered right, then as a written question until that's right too. Misses
/// come back a couple of questions later, correct-but-not-yet-learned cards a
/// little later still. The session ends when every card has been written.
struct LearnSession: Sendable {
    static let reaskAfterMiss = 2
    static let reaskAfterRecognized = 4

    let answerIn: AnswerSide
    let total: Int
    private let pool: [DrillCard]
    private let cards: [String: DrillCard]
    /// 0 = recognize (multiple choice), 1 = recall (written), 2 = learned.
    private var stage: [String: Int] = [:]
    private var queue: [String]
    private var asked = 0
    /// Whether each card was right the first time it was asked — what the
    /// spaced-repetition schedule should hear about.
    private(set) var firstTry: [String: Bool] = [:]

    init(cards: [DrillCard], pool: [DrillCard], answerIn: AnswerSide) {
        var unique: [String: DrillCard] = [:]
        var order: [String] = []
        for card in cards where unique[card.id] == nil {
            unique[card.id] = card
            order.append(card.id)
        }
        self.cards = unique
        self.queue = order
        self.total = order.count
        self.pool = pool
        self.answerIn = answerIn
    }

    var learned: Int { stage.values.filter { $0 >= 2 }.count }
    var isFinished: Bool { queue.isEmpty }

    mutating func next<G: RandomNumberGenerator>(using rng: inout G) -> DrillQuestion? {
        guard let id = queue.first, let card = cards[id] else { return nil }
        queue.removeFirst()
        let format: QuestionFormat = (stage[id] ?? 0) == 0 ? .multipleChoice : .written
        let kind = format.kind(answerInKorean: answerIn.answersInKorean(using: &rng))
        defer { asked += 1 }
        return DrillEngine.makeQuestion(id: asked, card: card, kind: kind, pool: pool, using: &rng)
    }

    mutating func record(_ question: DrillQuestion, correct: Bool) {
        let id = question.card.id
        if firstTry[id] == nil { firstTry[id] = correct }
        var current = stage[id] ?? 0
        if correct {
            // A written answer (including a multiple-choice question that fell
            // back to written) means the card is learned.
            current = question.kind.isMultipleChoice ? max(current, 1) : 2
        }
        stage[id] = current
        guard current < 2 else { return }
        let gap = correct ? Self.reaskAfterRecognized : Self.reaskAfterMiss
        queue.insert(id, at: min(gap, queue.count))
    }

    /// "Keep practicing": the learner answered right but wants the card again
    /// (a guess, a slip of memory). Call it on the session as it was *before*
    /// `record` — the card stays at its stage and comes back as soon as a miss
    /// would, but still counts as right the first time.
    mutating func practiceAgain(_ question: DrillQuestion) {
        let id = question.card.id
        if firstTry[id] == nil { firstTry[id] = true }
        queue.removeAll { $0 == id }
        queue.insert(id, at: min(Self.reaskAfterMiss, queue.count))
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
