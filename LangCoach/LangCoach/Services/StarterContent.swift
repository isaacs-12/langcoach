import Foundation
import SwiftData

/// Bundled, hand-written study material that needs no AI and no notes — so the
/// app is useful the moment it's installed, and on a flight with nothing set up.
enum StarterContent {
    struct Pack: Decodable, Identifiable {
        struct Card: Decodable {
            var korean: String
            var english: String
            var reading: String?
            var note: String?
        }
        var id: String
        var name: String
        var detail: String
        var symbol: String
        var cards: [Card]
    }

    static let packs: [Pack] = {
        guard let url = Bundle.main.url(forResource: "StarterPacks", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let packs = try? JSONDecoder().decode([Pack].self, from: data) else { return [] }
        return packs
    }()

    /// Adds a pack as a flashcard deck, and its full-sentence phrases to the
    /// offline sentence bank. No-op if the pack was already added (`seedID`).
    @MainActor
    @discardableResult
    static func install(_ pack: Pack, in context: ModelContext) -> Deck? {
        let seedID = pack.id
        let existing = try? context.fetch(FetchDescriptor<Deck>(predicate: #Predicate { $0.seedID == seedID }))
        if let existing, !existing.isEmpty { return existing.first }

        let deck = Deck(name: pack.name, detail: pack.detail, seedID: pack.id)
        context.insert(deck)
        for (offset, item) in pack.cards.enumerated() {
            // Stagger creation times so "in order" study follows the pack's order.
            let card = Flashcard(korean: item.korean, english: item.english, reading: item.reading ?? "",
                                 notes: item.note ?? "", deck: deck,
                                 createdAt: Date().addingTimeInterval(Double(offset) * 0.001))
            context.insert(card)
            // Multi-word phrases double as translation practice.
            if item.korean.contains(" ") {
                context.insert(PracticeSentence(korean: item.korean, english: item.english,
                                                note: item.note ?? "", difficulty: "easy"))
            }
        }
        try? context.save()
        return deck
    }
}
