import SwiftData
import SwiftUI

/// Sidebar selection: a single deck, the cross-deck "All Decks" pool, or (in
/// Hanja mode) the roots those decks share.
private enum DeckSelection: Hashable {
    case all
    case deck(Deck)
    case roots
}

struct FlashcardsView: View {
    @Environment(\.modelContext) private var context
    @Environment(AppNavigator.self) private var navigator
    @Query private var storedDecks: [Deck]
    @Query private var hanjaRecords: [HanjaCharacter]
    @AppStorage(HanjaMode.key) private var hanjaMode = false

    /// Decks newest first by when their material was taught: a lesson deck by
    /// its lesson's date, any other deck by when it was made.
    private var decks: [Deck] { Deck.newestFirst(storedDecks) }

    /// A deck opened from elsewhere (a lesson's Flashcards link) on a narrow screen.
    @State private var pushedDeck: DeckSelection?
    @State private var selection: DeckSelection? = .all
    @State private var studying: StudyRequest?
    @State private var drilling: DrillRequest?
    @State private var creatingDeck = false
    @State private var newDeckName = ""
    @State private var pendingDelete: Deck?

    /// Every card across every deck — the pool for cross-set study.
    private var allCards: [Flashcard] { decks.flatMap(\.allCards) }

    var body: some View {
        Group {
            if decks.isEmpty {
                emptyState
            } else {
                content
            }
        }
        .navigationTitle("Flashcards")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { creatingDeck = true } label: {
                    Label("New deck", systemImage: "plus")
                }
            }
        }
        .sessionCover(item: $studying) { request in
            StudySessionView(title: request.title, cards: request.cards)
        }
        .sessionCover(item: $drilling) { request in
            DrillSessionView(request: request)
        }
        .onChange(of: hanjaMode) { _, on in
            if !on {
                if selection == .roots { selection = .all }
                if pushedDeck == .roots { pushedDeck = nil }
            }
        }
        .alert("New deck", isPresented: $creatingDeck) {
            TextField("Deck name", text: $newDeckName)
            Button("Create") { createDeck() }
            Button("Cancel", role: .cancel) { newDeckName = "" }
        }
        .confirmationDialog(
            "Delete “\(pendingDelete?.name ?? "")”?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete deck and its cards", role: .destructive) {
                if let deck = pendingDelete { delete(deck) }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("This removes \(pendingDelete?.allCards.count ?? 0) cards and their review history from all your devices.")
        }
    }

    private var emptyState: some View {
        ScrollView {
            VStack(spacing: 18) {
                CalloutView(
                    systemImage: "rectangle.on.rectangle.angled",
                    title: "No decks yet",
                    message: "Create a deck and add cards by hand, let the AI pull vocabulary from a note in your Library, or start with a ready-made travel deck.",
                    actionTitle: "New deck",
                    action: { creatingDeck = true }
                )
                .frame(minHeight: 320)
                VStack(spacing: 8) {
                    ForEach(StarterContent.packs) { pack in
                        Button {
                            _ = StarterContent.install(pack, in: context)
                        } label: {
                            Label("Add “\(pack.name)”", systemImage: pack.symbol)
                                .frame(maxWidth: 340)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.bottom, 30)
            }
        }
    }

    private var content: some View {
        WidthReader { wide in
            if wide {
                ColumnSplit(sidebarWidth: 290) {
                    List(selection: $selection) { deckRows(selecting: true) }
                } detail: {
                    detail(for: selection ?? .all)
                }
                .onAppear { revealRequestedDeck(wide: true) }
                .onChange(of: navigator.revealDeck) { revealRequestedDeck(wide: true) }
            } else {
                List { deckRows(selecting: false) }
                    .navigationDestination(item: $pushedDeck) { detail(for: $0) }
                    .onAppear { revealRequestedDeck(wide: false) }
                    .onChange(of: navigator.revealDeck) { revealRequestedDeck(wide: false) }
            }
        }
        .navigationDestination(for: DeckSelection.self) { destination in
            detail(for: destination)
        }
    }

    @ViewBuilder
    private func detail(for destination: DeckSelection) -> some View {
        switch destination {
        case .all:
            AllDecksDetailView(cards: allCards, onStudy: { studying = $0 }, onDrill: { drilling = $0 })
        case .deck(let deck):
            DeckDetailView(deck: deck, allCards: allCards,
                           onStudy: { studying = $0 }, onDrill: { drilling = $0 })
                .id(deck.persistentModelID)
        case .roots:
            if hanjaMode {
                RootsView()
            } else {
                AllDecksDetailView(cards: allCards, onStudy: { studying = $0 }, onDrill: { drilling = $0 })
            }
        }
    }

    @ViewBuilder
    private func deckRows(selecting: Bool) -> some View {
        Section {
            row(for: .all, selecting: selecting) {
                HStack {
                    Label("All Decks", systemImage: "square.stack.3d.up")
                        .font(.body.weight(.medium))
                    Spacer()
                    let due = allCards.lazy.filter(\.isDue).count
                    if due > 0 { dueBadge(due) }
                }
                .padding(.vertical, 3)
            }
            if hanjaMode {
                row(for: .roots, selecting: selecting) {
                    HStack {
                        Label {
                            Text("Roots")
                        } icon: {
                            Text(hanja: "字")
                                .font(.system(size: 15, weight: .bold, design: .serif))
                                .foregroundStyle(Theme.accent)
                        }
                        .font(.body.weight(.medium))
                        Spacer()
                        let due = RootQueue.due(index: HanjaIndex(HanjaStore.rootWords(allCards)),
                                                records: HanjaStore.records(hanjaRecords)).count
                        if due > 0 { dueBadge(due) }
                    }
                    .padding(.vertical, 3)
                }
            }
        }
        Section("Decks") {
            ForEach(decks) { deck in
                row(for: .deck(deck), selecting: selecting) {
                    HStack(spacing: 10) {
                        Image(systemName: "rectangle.stack.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(deck.name).font(.body.weight(.medium)).lineLimit(1)
                            HStack(spacing: 4) {
                                Text("\(deck.allCards.count) card\(deck.allCards.count == 1 ? "" : "s")")
                                Text("·")
                                if deck.sourceDocument != nil {
                                    Image(systemName: "doc.text").imageScale(.small)
                                }
                                Text(deck.sortDate.formatted(date: .abbreviated, time: .omitted))
                            }
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if deck.dueCount > 0 { dueBadge(deck.dueCount) }
                    }
                    .padding(.vertical, 3)
                }
                .contextMenu {
                    Button(role: .destructive) { pendingDelete = deck } label: {
                        Label("Delete deck", systemImage: "trash")
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) { pendingDelete = deck } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
        }
    }

    /// A list row that selects (beside the detail pane) or pushes (stacked).
    @ViewBuilder
    private func row<Content: View>(
        for target: DeckSelection, selecting: Bool, @ViewBuilder content: () -> Content
    ) -> some View {
        #if os(macOS)
        content().tag(target)
        #else
        if selecting {
            Button {
                selection = target
            } label: {
                content().frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground((selection ?? .all) == target ? Theme.accent.opacity(0.16) : nil)
        } else {
            NavigationLink(value: target) { content() }
        }
        #endif
    }

    private func dueBadge(_ count: Int) -> some View {
        Text("\(count)")
            .font(.caption2.bold().monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Theme.brandGradient, in: Capsule())
            .accessibilityLabel("\(count) due")
    }

    /// Shows the deck another section asked for (`AppNavigator.show(_:)`):
    /// selected beside the list when wide, pushed when narrow.
    private func revealRequestedDeck(wide: Bool) {
        guard let deck = navigator.revealDeck else { return }
        navigator.revealDeck = nil
        selection = .deck(deck)
        if !wide { pushedDeck = .deck(deck) }
    }

    private func createDeck() {
        let name = newDeckName.trimmingCharacters(in: .whitespaces)
        newDeckName = ""
        guard !name.isEmpty else { return }
        let deck = Deck(name: name)
        context.insert(deck)
        try? context.save()
        selection = .deck(deck)
    }

    private func delete(_ deck: Deck) {
        if selection == .deck(deck) { selection = .all }
        context.delete(deck)
        try? context.save()
    }
}

// MARK: - All-decks detail

/// Cross-set study landing: study or quiz cards spanning every deck.
private struct AllDecksDetailView: View {
    let cards: [Flashcard]
    var onStudy: (StudyRequest) -> Void
    var onDrill: (DrillRequest) -> Void

    @State private var showSetup = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                PaneHeader(systemImage: "square.stack.3d.up.fill",
                           title: "All Decks",
                           subtitle: "Every card across every deck") {
                    StudyButton(title: "All Decks", pool: cards, distractorPool: cards,
                                showSetup: $showSetup, onStudy: onStudy, onDrill: onDrill)
                }
                DeckStats(cards: cards)
            }
            .padding()
            Divider()
            CalloutView(systemImage: "square.stack.3d.up",
                        title: "Study across all decks",
                        message: "Tap Study to review what's due, everything, or just your starred cards — as flashcards or a quick quiz.")
        }
        .background(PracticeBackground())
        .navigationTitle("All Decks")
        .inlineNavigationTitle()
    }
}

private struct DeckStats: View {
    let cards: [Flashcard]

    var body: some View {
        HStack(spacing: 10) {
            StatBadge(value: "\(cards.filter(\.isDue).count)", label: "Due", tint: Theme.accent)
            StatBadge(value: "\(cards.filter(\.isStarred).count)", label: "Starred", tint: Theme.warning)
            StatBadge(value: "\(cards.count)", label: "Total", tint: .secondary)
            Spacer(minLength: 0)
        }
    }
}

/// The "Study" button with its setup popover.
private struct StudyButton: View {
    let title: String
    let pool: [Flashcard]
    let distractorPool: [Flashcard]
    /// The pool is in an order the user chose (an arranged deck), so "In
    /// order" keeps it.
    var keepsOrder = false
    @Binding var showSetup: Bool
    var onStudy: (StudyRequest) -> Void
    var onDrill: (DrillRequest) -> Void

    var body: some View {
        Button { showSetup = true } label: {
            Label("Study", systemImage: "play.fill")
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(Theme.accent)
        .disabled(pool.isEmpty)
        .popover(isPresented: $showSetup, arrowEdge: .bottom) {
            StudySetupView(title: title, pool: pool, distractorPool: distractorPool,
                           keepsOrder: keepsOrder) { request in
                showSetup = false
                onStudy(request)
            } onDrill: { request in
                showSetup = false
                onDrill(request)
            }
        }
    }
}

// MARK: - Deck detail

private struct DeckDetailView: View {
    @Bindable var deck: Deck
    let allCards: [Flashcard]
    var onStudy: (StudyRequest) -> Void
    var onDrill: (DrillRequest) -> Void

    @Environment(\.modelContext) private var context
    @Environment(AppNavigator.self) private var navigator
    @Query(sort: \Deck.createdAt, order: .reverse) private var allDecks: [Deck]
    @State private var showSetup = false
    @State private var addingCard = false
    @State private var editing: Flashcard?
    @State private var search = ""
    @State private var renaming = false
    @State private var renameText = ""

    private var query: String { search.trimmingCharacters(in: .whitespaces) }

    private var visibleCards: [Flashcard] {
        let sorted = deck.orderedCards
        guard !query.isEmpty else { return sorted }
        return sorted.filter {
            $0.korean.localizedCaseInsensitiveContains(query) || $0.english.localizedCaseInsensitiveContains(query)
        }
    }

    /// The deck's description — unless it's only the "From <lesson>" line
    /// Extract vocab writes, which the lesson link below already says.
    private var headerSubtitle: String {
        if let lesson = deck.sourceDocument, deck.detail == "From \(lesson.title)" { return "" }
        return deck.detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                PaneHeader(systemImage: "rectangle.stack.fill",
                           title: deck.name,
                           subtitle: headerSubtitle) {
                    Button { addingCard = true } label: { Label("Add", systemImage: "plus") }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    StudyButton(title: deck.name, pool: deck.orderedCards, distractorPool: allCards,
                                keepsOrder: deck.isArranged,
                                showSetup: $showSetup, onStudy: onStudy, onDrill: onDrill)
                }
                // Hand-made decks link their lesson cards one by one instead.
                if deck.sourceDocument != nil {
                    DeckLessonsStrip(lessons: deck.lessons, deckName: deck.name)
                }
                DeckStats(cards: deck.allCards)
            }
            .padding()
            Divider()
            cardList
        }
        .background(PracticeBackground())
        .navigationTitle(deck.name)
        .inlineNavigationTitle()
        .toolbar {
            ToolbarItem(placement: .secondaryAction) {
                Button {
                    renameText = deck.name
                    renaming = true
                } label: {
                    Label("Rename deck", systemImage: "pencil")
                }
            }
        }
        .sheet(isPresented: $addingCard) { CardEditorView(deck: deck) }
        .sheet(item: $editing) { card in CardEditorView(deck: deck, card: card) }
        .alert("Rename deck", isPresented: $renaming) {
            TextField("Deck name", text: $renameText)
            Button("Rename") {
                let trimmed = renameText.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    deck.name = trimmed
                    try? context.save()
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var cardList: some View {
        if deck.allCards.isEmpty {
            CalloutView(systemImage: "plus.rectangle.on.rectangle",
                        title: "No cards in this deck",
                        message: "Add cards manually, or extract them from a note in your Library.",
                        actionTitle: "Add a card", action: { addingCard = true })
        } else {
            List {
                ForEach(visibleCards) { card in
                    cardRow(card)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                // Touch and drag to rearrange (not while a search hides cards).
                .onMove(perform: query.isEmpty ? move : nil)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .searchable(text: $search, prompt: "Search cards")
        }
    }

    @ViewBuilder
    private func cardRow(_ card: Flashcard) -> some View {
        HStack(spacing: 12) {
            Button {
                card.isStarred.toggle()
                try? context.save()
            } label: {
                Image(systemName: card.isStarred ? "star.fill" : "star")
                    .font(.system(size: 15))
                    .foregroundStyle(card.isStarred ? Theme.warning : .secondary)
            }
            .buttonStyle(.plain)
            .help(card.isStarred ? "Unstar this card" : "Star this card")
            VStack(alignment: .leading, spacing: 2) {
                Text(card.korean).font(.body.weight(.semibold))
                Text(card.english).font(.caption).foregroundStyle(.secondary)
                // The deck header already names the deck's own lesson.
                if let lesson = card.sourceDocument,
                   lesson.persistentModelID != deck.sourceDocument?.persistentModelID {
                    LessonLink(doc: lesson, compact: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { editing = card }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Edit this card")
            if card.isNew {
                Text("NEW")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Theme.accent)
                    .padding(.vertical, 3).padding(.horizontal, 8)
                    .background(Theme.accent.opacity(0.12), in: Capsule())
            } else {
                Text(card.isDue ? "due" : "in \(SRS.shortDuration(card.dueDate.timeIntervalSinceNow))")
                    .font(.caption2).foregroundStyle(card.isDue ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.tertiary))
            }
            SpeakButton(text: card.korean, size: .footnote)
        }
        .padding(.vertical, 8).padding(.horizontal, 12)
        .background(.background.secondary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.05)))
        .contextMenu {
            Button { editing = card } label: { Label("Edit", systemImage: "pencil") }
            Button {
                card.isStarred.toggle()
                try? context.save()
            } label: {
                Label(card.isStarred ? "Unstar" : "Star",
                      systemImage: card.isStarred ? "star.slash" : "star")
            }
            moveMenu(card)
            if let lesson = card.sourceDocument {
                Button { navigator.show(lesson) } label: {
                    Label("Open lesson “\(lesson.title)”", systemImage: "doc.text")
                }
            }
            Button(role: .destructive) { delete(card) } label: { Label("Delete card", systemImage: "trash") }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { delete(card) } label: { Label("Delete", systemImage: "trash") }
            Button { editing = card } label: { Label("Edit", systemImage: "pencil") }
                .tint(Theme.accent)
        }
    }

    /// Moves a card to another deck, keeping its review history.
    @ViewBuilder
    private func moveMenu(_ card: Flashcard) -> some View {
        let others = allDecks.filter { $0.persistentModelID != deck.persistentModelID }
        if !others.isEmpty {
            Menu {
                ForEach(others) { other in
                    Button(other.name) {
                        card.deck = other
                        // Unplaced, so it shows at the top of its new deck.
                        card.position = 0
                        try? context.save()
                    }
                }
            } label: {
                Label("Move to", systemImage: "folder")
            }
        }
    }

    /// Saves a drag in the card list as the deck's hand arrangement.
    private func move(from source: IndexSet, to destination: Int) {
        var cards = deck.orderedCards
        cards.move(fromOffsets: source, toOffset: destination)
        deck.arrange(cards)
        try? context.save()
    }

    private func delete(_ card: Flashcard) {
        context.delete(card)
        try? context.save()
    }
}
