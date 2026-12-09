import Foundation
import SwiftData

/// A named collection of flashcards (e.g. "Lesson 12 vocab", "Verbs").
///
/// Like every model in the app, this follows the rules iCloud (CloudKit) sync
/// imposes: every stored property has a default value and every relationship
/// is optional. Use `allCards` rather than the optional `cards` when reading.
@Model
final class Deck {
    var name: String = ""
    var detail: String = ""
    var createdAt: Date = Date()
    /// Identifies a deck created from bundled starter content (see
    /// `StarterContent`), so it's offered once rather than duplicated. Empty for
    /// decks the user made.
    var seedID: String = ""
    /// The lesson this deck was made from (Extract vocab › New deck), or nil for
    /// decks made by hand. Inverse of `StudyDocument.decks`.
    var sourceDocument: StudyDocument? = nil

    @Relationship(deleteRule: .cascade, inverse: \Flashcard.deck)
    var cards: [Flashcard]? = []

    init(name: String, detail: String = "", createdAt: Date = .now, seedID: String = "") {
        self.name = name
        self.detail = detail
        self.createdAt = createdAt
        self.seedID = seedID
    }

    /// The deck's cards (never nil — an unloaded/empty relationship reads as []).
    var allCards: [Flashcard] { cards ?? [] }

    /// The deck's cards in the order it shows them. Until the user drags them
    /// into an order, newest-taught first; after that, their arrangement, with
    /// cards added since (still unplaced) on top, newest first.
    var orderedCards: [Flashcard] {
        let cards = allCards
        let placed = cards.filter { $0.position > 0 }
            .sorted { ($0.position, $0.createdAt) < ($1.position, $1.createdAt) }
        return Flashcard.newestFirst(cards.filter { $0.position <= 0 }) + placed
    }

    /// Whether the user has arranged this deck's cards by hand.
    var isArranged: Bool { allCards.contains { $0.position > 0 } }

    /// Saves `cards` (the whole deck, in its new order) as the hand arrangement.
    func arrange(_ cards: [Flashcard]) {
        for (offset, card) in cards.enumerated() where card.position != offset + 1 {
            card.position = offset + 1
        }
    }

    /// Cards that are due for review right now.
    func dueCards(asOf date: Date = .now) -> [Flashcard] {
        allCards.filter { $0.dueDate <= date }.sorted { $0.dueDate < $1.dueDate }
    }

    /// When this deck's material was taught: the newest lesson it holds when it
    /// was made from a lesson, otherwise when it was created. Decks sort by this.
    var sortDate: Date {
        LessonChronology.deckDate(ownLesson: sourceDocument?.lessonDate,
                                  cardLessons: allCards.compactMap { $0.sourceDocument?.lessonDate },
                                  created: createdAt)
    }

    /// Decks ordered by `sortDate`, newest first.
    static func newestFirst(_ decks: [Deck]) -> [Deck] {
        decks.map { (deck: $0, key: (date: $0.sortDate, created: $0.createdAt)) }
            .sorted { LessonChronology.newerFirst($0.key, $1.key) }
            .map(\.deck)
    }

    /// The lessons this deck's material comes from — its own, then its cards' —
    /// newest first, without repeats.
    var lessons: [StudyDocument] {
        var seen = Set<PersistentIdentifier>()
        let docs = ([sourceDocument] + allCards.map(\.sourceDocument)).compactMap { $0 }
            .filter { seen.insert($0.persistentModelID).inserted }
        return StudyDocument.newestFirst(docs)
    }

    var newCount: Int { allCards.filter(\.isNew).count }
    var dueCount: Int { allCards.filter(\.isDue).count }
}
