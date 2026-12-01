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

    /// Cards that are due for review right now.
    func dueCards(asOf date: Date = .now) -> [Flashcard] {
        allCards.filter { $0.dueDate <= date }.sorted { $0.dueDate < $1.dueDate }
    }

    var newCount: Int { allCards.filter(\.isNew).count }
    var dueCount: Int { allCards.filter(\.isDue).count }
}
