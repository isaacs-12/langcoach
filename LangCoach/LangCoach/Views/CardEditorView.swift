import SwiftData
import SwiftUI

/// Creates a card in `deck`, or edits `card` when one is passed.
struct CardEditorView: View {
    let deck: Deck
    var card: Flashcard? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    @State private var korean = ""
    @State private var english = ""
    @State private var reading = ""
    @State private var example = ""
    @State private var notes = ""
    @State private var keepOpen = true
    @State private var savedCount = 0
    /// Adding a card to a deck by hand makes it the default for "Add to flashcards".
    @AppStorage(DeckMemory.key) private var lastDeckData: Data?
    @FocusState private var koreanFocused: Bool

    private var isEditing: Bool { card != nil }

    private var canSave: Bool {
        !korean.trimmingCharacters(in: .whitespaces).isEmpty
            && !english.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Korean", text: $korean)
                        .answerInput()
                        .focused($koreanFocused)
                    TextField("English", text: $english)
                }
                Section("Optional") {
                    TextField("Reading / romanization", text: $reading)
                        .answerInput()
                    TextField("Example sentence", text: $example, axis: .vertical)
                        .lineLimit(2...4)
                    TextField("Notes", text: $notes, axis: .vertical)
                        .lineLimit(1...3)
                }
                if !isEditing {
                    Section {
                        Toggle("Add another after saving", isOn: $keepOpen)
                    } footer: {
                        if savedCount > 0 {
                            Text("\(savedCount) card\(savedCount == 1 ? "" : "s") added to \(deck.name).")
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isEditing ? "Edit card" : "New card")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(savedCount > 0 ? "Done" : "Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!canSave)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .sheetFrame(width: 460, height: 460)
        .onAppear {
            if let card {
                korean = card.korean
                english = card.english
                reading = card.reading
                example = card.example
                notes = card.notes
            } else {
                koreanFocused = true
            }
        }
    }

    private func save() {
        let trimmed = (
            korean: korean.trimmingCharacters(in: .whitespaces),
            english: english.trimmingCharacters(in: .whitespaces),
            reading: reading.trimmingCharacters(in: .whitespaces),
            example: example.trimmingCharacters(in: .whitespaces),
            notes: notes.trimmingCharacters(in: .whitespaces)
        )
        if let card {
            card.korean = trimmed.korean
            card.english = trimmed.english
            card.reading = trimmed.reading
            card.example = trimmed.example
            card.notes = trimmed.notes
            try? context.save()
            dismiss()
            return
        }
        context.insert(Flashcard(korean: trimmed.korean, english: trimmed.english, reading: trimmed.reading,
                                 example: trimmed.example, notes: trimmed.notes, deck: deck))
        try? context.save()
        lastDeckData = DeckMemory.data(for: deck)
        savedCount += 1
        if keepOpen {
            korean = ""; english = ""; reading = ""; example = ""; notes = ""
            koreanFocused = true
        } else {
            dismiss()
        }
    }
}
