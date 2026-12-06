import SwiftData
import SwiftUI

/// The state of a single word's dictionary lookup.
enum LookupState {
    case loading
    case loaded(WordDefinition)
    case failed(String)
}

/// Which practice screen a tapped word came from. Words can be saved as
/// flashcards from practice screens; the user picks the deck (`AddToDeckControl`).
enum PracticeSource {
    case conversation
    case translation
}

/// Renders Korean text as a run of individually tappable words. Tapping a word
/// (double-click on macOS) shows its dictionary form + meaning in a popover
/// anchored to that word.
///
/// Every definition is cached in the user's personal dictionary (`WordEntry`),
/// so a word looked up once answers instantly afterwards — including offline.
///
/// This replaces `.textSelection(.enabled)` on the Korean it renders — for a study
/// app, tapping to look a word up is the more valuable gesture; the context
/// menu keeps "Copy" available.
struct TappableKoreanText: View {
    let text: String
    /// The practice screen this text lives on. When nil, the "Add to
    /// flashcards" action is hidden.
    var source: PracticeSource? = nil

    @Environment(Coach.self) private var coach
    @Environment(NoteProcessor.self) private var processor
    @Environment(\.modelContext) private var modelContext

    @State private var openIndex: Int?
    @State private var hoverIndex: Int?
    @State private var lookups: [Int: LookupState] = [:]
    /// Token index → name of the deck it was saved to this session (popover state).
    @State private var savedDecks: [Int: String] = [:]

    /// Whitespace-separated tokens, kept with their punctuation for display.
    private var tokens: [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    #if os(macOS)
    private static let tapCount = 2
    private static let hint = "Double-click a word to see its dictionary form and meaning"
    #else
    private static let tapCount = 1
    private static let hint = "Tap a word to see its dictionary form and meaning"
    #endif

    var body: some View {
        FlowLayout(spacing: 4) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { index, token in
                wordView(token, index)
            }
        }
        .help(Self.hint)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func wordView(_ token: String, _ index: Int) -> some View {
        let clean = Self.core(token)
        let interactive = !clean.isEmpty && Hangul.containsHangul(clean)
        let active = hoverIndex == index || openIndex == index
        Text(token)
            .padding(.horizontal, 2)
            .background(
                active ? Theme.accent.opacity(0.16) : Color.clear,
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .onHover { inside in
                guard interactive else { return }
                if inside {
                    hoverIndex = index
                } else if hoverIndex == index {
                    hoverIndex = nil
                }
            }
            .onTapGesture(count: Self.tapCount) {
                guard interactive else { return }
                openIndex = index
                lookUp(clean, at: index)
            }
            .popover(isPresented: binding(for: index), arrowEdge: .bottom) {
                WordDefinitionPopover(
                    word: clean,
                    state: lookups[index] ?? .loading,
                    canSave: source != nil,
                    savedToDeck: savedDecks[index],
                    onSave: { def, deck in
                        saveFlashcard(def, tappedWord: clean, to: deck)
                        savedDecks[index] = deck.name
                    }
                )
                .wordLookupPresentation()
            }
            .contextMenu {
                Button("Copy") { Clipboard.copy(token) }
                Button("Copy message") { Clipboard.copy(text) }
                Button("Speak") { Speaker.shared.speak(text) }
            }
    }

    private func binding(for index: Int) -> Binding<Bool> {
        Binding(
            get: { openIndex == index },
            set: { shown in if !shown, openIndex == index { openIndex = nil } }
        )
    }

    private func lookUp(_ word: String, at index: Int) {
        // Already resolved for this bubble.
        if case .loaded = lookups[index] { return }
        // The personal dictionary answers instantly, and offline.
        if let entry = cachedEntry(for: word) {
            lookups[index] = .loaded(entry.definition)
            fillHanja(entry, at: index)
            return
        }
        guard coach.canUseAI else {
            lookups[index] = .failed(
                coach.readiness == .offline
                    ? "You're offline, and this word isn't in your dictionary yet. Words you look up while online are saved for next time."
                    : "Set up AI coaching in Settings to look words up.")
            return
        }
        lookups[index] = .loading
        let sentence = text
        Task {
            do {
                let def = try await coach.defineWord(word, in: sentence)
                HanjaStore.upsert(def.characters, in: modelContext)
                modelContext.insert(WordEntry(def, word: word))
                try? modelContext.save()
                lookups[index] = .loaded(def)
            } catch {
                lookups[index] = .failed(error.localizedDescription)
            }
        }
    }

    /// In Hanja mode, a word saved in the dictionary before hanja was looked up
    /// gets its hanja now; the peek fills in when it arrives.
    private func fillHanja(_ entry: WordEntry, at index: Int) {
        guard HanjaMode.isEnabled, !entry.hanjaChecked, coach.canUseCloudAI else { return }
        let root = entry.dictionaryForm.isEmpty ? entry.word : entry.dictionaryForm
        Task {
            guard let annotation = try? await coach.annotateHanja([root]).first else { return }
            HanjaStore.upsert(annotation.characters, in: modelContext)
            let readings = HanjaStore.readings(in: modelContext, adding: annotation.characters)
            entry.hanja = Hanja.align(korean: root, hanja: annotation.hanja, readings: readings)
            entry.hanjaChecked = true
            try? modelContext.save()
            if case .loaded = lookups[index] { lookups[index] = .loaded(entry.definition) }
        }
    }

    private func cachedEntry(for word: String) -> WordEntry? {
        var descriptor = FetchDescriptor<WordEntry>(
            predicate: #Predicate { $0.word == word },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        return (try? modelContext.fetch(descriptor))?.first
    }

    /// Saves a looked-up word as a flashcard in the deck the user picked. Skips
    /// the insert if the same word is already in that deck (no duplicates).
    private func saveFlashcard(_ def: WordDefinition, tappedWord: String, to deck: Deck) {
        let korean = def.dictionaryForm.isEmpty ? tappedWord : def.dictionaryForm
        guard !korean.isEmpty else { return }
        if deck.allCards.contains(where: { $0.korean == korean }) {
            try? modelContext.save()
            return
        }
        let card = Flashcard(
            korean: korean,
            english: def.meaning,
            reading: def.reading,
            example: text,
            notes: def.note,
            deck: deck
        )
        // A lookup done in Hanja mode already knows the hanja.
        card.hanja = def.hanja ?? ""
        card.hanjaChecked = def.hanja != nil
        modelContext.insert(card)
        try? modelContext.save()
        if !card.hanjaChecked { processor.annotateHanjaPending() }
    }

    /// Strips leading/trailing punctuation so "먹었어요?" looks up as "먹었어요".
    private static func core(_ w: String) -> String {
        w.trimmingCharacters(in: CharacterSet.punctuationCharacters
            .union(.symbols)
            .union(.whitespacesAndNewlines))
    }
}

/// The card shown when a word is tapped: dictionary form, part of speech, reading,
/// meaning, and a usage note — or a loading / error state.
struct WordDefinitionPopover: View {
    let word: String
    let state: LookupState
    /// Whether this text supports saving words as flashcards.
    var canSave: Bool = false
    /// The deck this word was already saved to, if any (shows a confirmed state).
    var savedToDeck: String? = nil
    var onSave: ((WordDefinition, Deck) -> Void)? = nil

    @AppStorage(HanjaMode.key) private var hanjaMode = false
    /// A character opened from the hanja line, shown in place of the word.
    @State private var focusedCharacter: String?

    var body: some View {
        Group {
            if let focusedCharacter {
                characterPage(focusedCharacter)
            } else {
                switch state {
                case .loading: loadingView
                case .loaded(let def): loadedView(def)
                case .failed(let message): failedView(message)
                }
            }
        }
        .padding(16)
        .popoverCardWidth(focusedCharacter == nil ? 270 : 340)
    }

    /// A character's page inside the peek, with a way back to the word —
    /// opening another sheet from a popover isn't reliable on every platform.
    private func characterPage(_ character: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { focusedCharacter = nil } label: {
                Label(word, systemImage: "chevron.left").font(.callout.weight(.medium))
            }
            .buttonStyle(.borderless)
            ViewThatFits(in: .vertical) {
                HanjaCharacterView(character: character)
                ScrollView { HanjaCharacterView(character: character) }
            }
        }
    }

    private var loadingView: some View {
        VStack(alignment: .leading, spacing: 12) {
            headline(word)
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Looking up…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func loadedView(_ def: WordDefinition) -> some View {
        let root = def.dictionaryForm.isEmpty ? word : def.dictionaryForm
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                headline(root)
                if !def.partOfSpeech.isEmpty {
                    Text(def.partOfSpeech)
                        .font(.caption2.weight(.semibold))
                        .padding(.vertical, 2).padding(.horizontal, 7)
                        .background(Theme.accent.opacity(0.14), in: Capsule())
                        .foregroundStyle(Theme.accent)
                }
                Spacer(minLength: 0)
                SpeakButton(text: root)
            }
            if !def.reading.isEmpty {
                Text(def.reading)
                    .font(.callout.italic())
                    .foregroundStyle(.secondary)
            }
            // Show the origin only when the tapped form differs from the root.
            if root != word {
                (Text(Image(systemName: "arrow.turn.down.right")) + Text("  from ") + Text(word).fontWeight(.medium))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            if hanjaMode, let hanja = def.hanja, !hanja.isEmpty {
                HanjaLine(hanja: hanja) { focusedCharacter = $0 }
            }
            Divider()
            if !def.meaning.isEmpty {
                Text(def.meaning)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !def.note.isEmpty {
                Text(def.note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if canSave, let onSave {
                Divider()
                AddToDeckControl(addedTo: savedToDeck) { deck in onSave(def, deck) }
            }
        }
    }

    private func failedView(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            headline(word)
            Label("Couldn't look this up", systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.medium))
                .foregroundStyle(Theme.warning)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func headline(_ s: String) -> some View {
        Text(s)
            .font(.title2.bold())
            .foregroundStyle(Theme.brandGradient)
    }
}
