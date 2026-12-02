import SwiftData
import SwiftUI

/// "Add to playlist" for flashcards: one tap adds to the deck you last chose on
/// purpose; a menu picks another deck or makes a new one. Used in the word
/// lookup popover. The remembered deck is per device (`DeckMemory`).
struct AddToDeckControl: View {
    /// Name of the deck this word was already added to (shows a confirmed state).
    var addedTo: String?
    /// Adds the card to `deck` (inserting and saving it); the control then
    /// remembers `deck` as the default.
    var onAdd: (Deck) -> Void

    @Environment(\.modelContext) private var context
    @Query(sort: \Deck.createdAt, order: .reverse) private var decks: [Deck]
    @AppStorage(DeckMemory.key) private var lastDeckData: Data?

    @State private var creating = false
    @State private var newDeckName = ""

    private var lastDeck: Deck? { DeckMemory.deck(from: lastDeckData, in: decks) }

    var body: some View {
        if let addedTo {
            Label("Added to \(addedTo)", systemImage: "checkmark.circle.fill")
                .font(.callout.weight(.medium))
                .foregroundStyle(Theme.success)
                .lineLimit(2)
        } else if creating {
            newDeckForm
        } else if let lastDeck {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    add(to: lastDeck)
                } label: {
                    Label("Add to \(lastDeck.name)", systemImage: "plus.circle")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Theme.accent)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                deckMenu(label: "Choose another deck")
                    .font(.caption)
            }
        } else if decks.isEmpty {
            Button {
                creating = true
            } label: {
                Label("Add to a new deck…", systemImage: "plus.circle")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Theme.accent)
            }
            .buttonStyle(.plain)
        } else {
            deckMenu(label: "Add to flashcards…", systemImage: "plus.circle")
                .font(.callout.weight(.medium))
        }
    }

    private func deckMenu(label: String, systemImage: String? = nil) -> some View {
        Menu {
            Section("Add to") {
                ForEach(decks) { deck in
                    Button(deck.name) { add(to: deck) }
                }
            }
            Button {
                creating = true
            } label: {
                Label("New deck…", systemImage: "plus")
            }
        } label: {
            if let systemImage {
                Label(label, systemImage: systemImage).foregroundStyle(Theme.accent)
            } else {
                Text(label).foregroundStyle(Theme.accent)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
    }

    private var newDeckForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("New deck name", text: $newDeckName)
                .textFieldStyle(.roundedBorder)
                .onSubmit(createDeck)
            HStack {
                Button("Cancel") {
                    creating = false
                    newDeckName = ""
                }
                Spacer()
                Button("Create & add", action: createDeck)
                    .buttonStyle(.borderedProminent)
                    .disabled(newDeckName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .controlSize(.small)
        }
    }

    private func createDeck() {
        let name = newDeckName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let deck = Deck(name: name)
        context.insert(deck)
        creating = false
        newDeckName = ""
        add(to: deck)
    }

    private func add(to deck: Deck) {
        onAdd(deck)
        // After onAdd saved the context, so a new deck has its permanent ID.
        lastDeckData = DeckMemory.data(for: deck)
    }
}
