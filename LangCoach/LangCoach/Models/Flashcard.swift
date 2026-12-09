import Foundation
import SwiftData

/// A single vocab/phrase flashcard with SM-2 spaced-repetition scheduling state.
@Model
final class Flashcard {
    var korean: String = ""
    var english: String = ""
    /// Optional romanization / pronunciation hint.
    var reading: String = ""
    /// Optional example sentence (Korean) or usage note.
    var example: String = ""
    var notes: String = ""
    var createdAt: Date = Date()
    /// Whether the user has starred this card for focused study.
    var isStarred: Bool = false
    /// The Korean with hanja in place of its Sino-Korean syllables ("學校",
    /// "先生님"); "" for a native word or before it's been looked up.
    var hanja: String = ""
    /// Whether `hanja` has been looked up (so "" means native, not unknown).
    var hanjaChecked: Bool = false
    /// Where the user dragged this card in its deck (1 = top); 0 until the deck
    /// is arranged by hand, and for cards added since. See `Deck.orderedCards`.
    var position: Int = 0

    // MARK: SM-2 scheduling state
    var dueDate: Date = Date()
    /// Inter-repetition interval in days.
    var intervalDays: Double = 0
    /// Ease factor (SM-2), starts at 2.5.
    var ease: Double = 2.5
    /// Number of successful repetitions in a row.
    var reps: Int = 0
    /// Number of times the card has lapsed (been forgotten).
    var lapses: Int = 0
    var lastReviewed: Date? = nil

    var deck: Deck? = nil
    /// The lesson this card was extracted from, or nil for cards made by hand.
    /// Kept when the card moves deck. Inverse of `StudyDocument.flashcards`.
    var sourceDocument: StudyDocument? = nil

    init(
        korean: String,
        english: String,
        reading: String = "",
        example: String = "",
        notes: String = "",
        deck: Deck? = nil,
        sourceDocument: StudyDocument? = nil,
        createdAt: Date = .now
    ) {
        self.korean = korean
        self.english = english
        self.reading = reading
        self.example = example
        self.notes = notes
        self.deck = deck
        self.sourceDocument = sourceDocument
        self.createdAt = createdAt
        self.dueDate = createdAt
    }

    /// When this card's material was taught: its lesson's date, or when it was made.
    var sortDate: Date {
        LessonChronology.cardDate(lesson: sourceDocument?.lessonDate, created: createdAt)
    }

    /// Cards ordered by `sortDate`, newest first (ties: newest made first).
    static func newestFirst(_ cards: [Flashcard]) -> [Flashcard] {
        cards.map { (card: $0, key: (date: $0.sortDate, created: $0.createdAt)) }
            .sorted { LessonChronology.newerFirst($0.key, $1.key) }
            .map(\.card)
    }

    /// Cards ordered by `sortDate`, oldest first — natural reading order.
    static func oldestFirst(_ cards: [Flashcard]) -> [Flashcard] {
        cards.map { (card: $0, key: (date: $0.sortDate, created: $0.createdAt)) }
            .sorted { LessonChronology.olderFirst($0.key, $1.key) }
            .map(\.card)
    }

    /// Never successfully reviewed and never lapsed — i.e. truly unseen. (A card
    /// that was just forgotten also has `reps == 0`, but it isn't new.)
    var isNew: Bool { reps == 0 && lastReviewed == nil }
    var isDue: Bool { dueDate <= .now }

    // MARK: Scheduling

    var srsState: SRSState {
        get {
            SRSState(dueDate: dueDate, intervalDays: intervalDays, ease: ease,
                     reps: reps, lapses: lapses, lastReviewed: lastReviewed)
        }
        set {
            dueDate = newValue.dueDate
            intervalDays = newValue.intervalDays
            ease = newValue.ease
            reps = newValue.reps
            lapses = newValue.lapses
            lastReviewed = newValue.lastReviewed
        }
    }

    /// Record a review, moving the card to its next due date.
    func review(_ grade: ReviewGrade, now: Date = .now) {
        srsState = SRS.next(grade, from: srsState, now: now)
    }

    /// A detached value copy for working out shared hanja roots.
    var rootWord: RootWord {
        RootWord(id: "\(persistentModelID.hashValue)", korean: korean.trimmingCharacters(in: .whitespaces),
                 english: english, hanja: hanja)
    }

    /// A detached value copy for drill generation.
    var drillCard: DrillCard {
        DrillCard(id: "\(persistentModelID.hashValue)", korean: korean, english: english,
                  reading: reading, example: example)
    }
}
