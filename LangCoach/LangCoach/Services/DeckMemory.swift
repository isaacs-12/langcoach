import Foundation
import SwiftData

/// Remembers the deck the user last added cards to on purpose, so the next
/// "Add to flashcards" defaults there, like "add to playlist". Stored per device
/// in UserDefaults; views bind it with `@AppStorage(DeckMemory.key)`.
enum DeckMemory {
    static let key = "flashcards.lastDeck"

    /// The remembered deck, if it still exists among `decks`.
    static func deck(from data: Data?, in decks: [Deck]) -> Deck? {
        guard let data,
              let id = try? JSONDecoder().decode(PersistentIdentifier.self, from: data) else { return nil }
        return decks.first { $0.persistentModelID == id }
    }

    /// Encodes `deck` for storage. Call after the context is saved: a new deck's
    /// identifier is temporary until then.
    static func data(for deck: Deck) -> Data? {
        try? JSONEncoder().encode(deck.persistentModelID)
    }
}
