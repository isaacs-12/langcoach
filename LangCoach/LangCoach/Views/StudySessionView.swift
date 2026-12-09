import SwiftData
import SwiftUI

// MARK: - Session configuration

/// Which subset of cards to study.
enum StudyFilter: String, CaseIterable, Identifiable {
    case due
    case all
    case starred

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "All"
        case .starred: return "Starred"
        case .due: return "Due"
        }
    }
}

/// The order cards are presented in during a session.
enum StudyOrder: String, CaseIterable, Identifiable {
    case inOrder
    case shuffle

    var id: String { rawValue }
    var label: String { self == .inOrder ? "In order" : "Shuffle" }
}

/// Builds the ordered queue for a session from a pool of cards.
/// `keepsOrder`: the pool is already in the user's own order (an arranged
/// deck), which "In order" then follows instead of the lesson order.
func resolveStudyCards(_ pool: [Flashcard], filter: StudyFilter, order: StudyOrder,
                       keepsOrder: Bool = false) -> [Flashcard] {
    var result: [Flashcard]
    switch filter {
    case .all: result = pool
    case .starred: result = pool.filter(\.isStarred)
    case .due: result = pool.filter(\.isDue)
    }
    switch order {
    case .inOrder:
        // Natural reading order (lesson by lesson, oldest first) for browsing;
        // due date when cramming what's due.
        if filter == .due {
            result.sort { $0.dueDate < $1.dueDate }
        } else if !keepsOrder {
            result = Flashcard.oldestFirst(result)
        }
    case .shuffle:
        result.shuffle()
    }
    return result
}

/// A resolved request to study a specific set of cards. Identifiable so it can drive a cover.
struct StudyRequest: Identifiable {
    let id = UUID()
    let title: String
    let cards: [Flashcard]
}

/// A request to run a quiz drill.
struct DrillRequest: Identifiable {
    let id = UUID()
    let title: String
    /// Cards to quiz, in priority order.
    let cards: [Flashcard]
    /// Cards wrong answers are drawn from.
    let pool: [Flashcard]
    var kinds: [DrillKind] = [.meaningChoice, .koreanChoice, .listening, .typing]
    var count: Int = 12
    /// A fixed quiz, or an adaptive Learn session that repeats cards until learned.
    var mode: DrillMode = .quiz
    /// Learn mode: which language the learner answers in.
    var answerIn: AnswerSide = .both
}

enum DrillMode { case quiz, learn }

/// The three ways to study a set of cards, chosen in `StudySetupView`.
enum StudyMode: String, CaseIterable, Identifiable {
    case flashcards, learn, quiz

    var id: String { rawValue }

    var label: String {
        switch self {
        case .flashcards: return "Flashcards"
        case .learn: return "Learn"
        case .quiz: return "Quiz"
        }
    }

    var symbol: String {
        switch self {
        case .flashcards: return "rectangle.on.rectangle.angled"
        case .learn: return "graduationcap"
        case .quiz: return "bolt.fill"
        }
    }

    var blurb: String {
        switch self {
        case .flashcards: return "Flip each card, then grade how well you knew it."
        case .learn: return "Multiple choice first, then written. Missed cards come back until you've got them all."
        case .quiz: return "A one-pass test with the question types you pick."
        }
    }
}

// MARK: - Setup

/// Lets the user pick what to study from a pool of cards and how — flashcards
/// (either side, optionally typing the answer), Learn, or a quiz with chosen
/// question types — then starts it. Choices are remembered between sessions.
struct StudySetupView: View {
    let title: String
    let pool: [Flashcard]
    /// Every card the user has — the source of wrong answers for drills.
    let distractorPool: [Flashcard]
    /// The pool is in the user's own order; "In order" follows it.
    let keepsOrder: Bool
    var onStudy: (StudyRequest) -> Void
    var onDrill: (DrillRequest) -> Void

    @State private var filter: StudyFilter
    @State private var order: StudyOrder = .inOrder
    @AppStorage("study.mode") private var mode: StudyMode = .flashcards
    @AppStorage("study.answerIn") private var answerIn: AnswerSide = .english
    @AppStorage("study.typeAnswers") private var typeAnswers = false
    @AppStorage("study.quizFormats") private var quizFormatsRaw = "multipleChoice,written"

    init(title: String, pool: [Flashcard], distractorPool: [Flashcard], keepsOrder: Bool = false,
         onStudy: @escaping (StudyRequest) -> Void, onDrill: @escaping (DrillRequest) -> Void) {
        self.title = title
        self.pool = pool
        self.distractorPool = distractorPool
        self.keepsOrder = keepsOrder
        self.onStudy = onStudy
        self.onDrill = onDrill
        // Default to what's due when there is something due.
        _filter = State(initialValue: pool.contains(where: \.isDue) ? .due : .all)
    }

    private var resolved: [Flashcard] {
        // Learn and Quiz always mix the order; only flashcards offer "in order".
        resolveStudyCards(pool, filter: filter, order: mode == .flashcards ? order : .shuffle,
                          keepsOrder: keepsOrder)
    }

    private var quizFormats: Set<QuestionFormat> {
        Set(quizFormatsRaw.split(separator: ",").compactMap { QuestionFormat(rawValue: String($0)) })
    }

    private func toggle(_ format: QuestionFormat) {
        var formats = quizFormats
        if formats.contains(format) { formats.remove(format) } else { formats.insert(format) }
        quizFormatsRaw = QuestionFormat.allCases.filter(formats.contains).map(\.rawValue).joined(separator: ",")
    }

    private var canStart: Bool {
        !resolved.isEmpty && (mode != .quiz || !quizFormats.isEmpty)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Study \(title)").font(.system(.headline, design: .rounded))
                VStack(alignment: .leading, spacing: 6) {
                    PillPicker(items: StudyMode.allCases, selection: $mode) { $0.label }
                    Text(mode.blurb).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 6) {
                    FieldLabel(text: "Cards")
                    PillPicker(items: StudyFilter.allCases, selection: $filter) { $0.label }
                }
                if mode == .flashcards {
                    VStack(alignment: .leading, spacing: 6) {
                        FieldLabel(text: "Order")
                        PillPicker(items: StudyOrder.allCases, selection: $order) { $0.label }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    FieldLabel(text: "Answer in")
                    PillPicker(items: AnswerSide.allCases, selection: $answerIn) { $0.label }
                }
                if mode == .flashcards {
                    Toggle(isOn: $typeAnswers) {
                        Label("Type my answers", systemImage: "keyboard")
                            .font(.subheadline.weight(.medium))
                    }
                    .tint(Theme.accent)
                }
                if mode == .quiz {
                    VStack(alignment: .leading, spacing: 8) {
                        FieldLabel(text: "Question types")
                        FlowLayout(spacing: 8) {
                            ForEach(QuestionFormat.allCases) { format in
                                Button { toggle(format) } label: {
                                    Label(format.label, systemImage: format.symbol)
                                }
                                .buttonStyle(ChipStyle(selected: quizFormats.contains(format)))
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        // The start button stays on screen however far the options scroll.
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                Text("\(resolved.count) card\(resolved.count == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary)
                Button(action: start) {
                    Label("Start \(mode.label.lowercased())", systemImage: mode.symbol)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(Theme.accent)
                .disabled(!canStart)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.bar)
        }
        .frame(minWidth: 320, idealHeight: 500)
        .presentationDetents([.medium, .large])
    }

    private func start() {
        let cards = resolved
        switch mode {
        case .flashcards:
            onStudy(StudyRequest(title: title, cards: cards))
        case .learn:
            onDrill(DrillRequest(title: title, cards: cards, pool: distractorPool,
                                 count: cards.count, mode: .learn, answerIn: answerIn))
        case .quiz:
            onDrill(DrillRequest(title: title, cards: cards, pool: distractorPool,
                                 kinds: QuestionFormat.kinds(quizFormats, answerIn: answerIn),
                                 count: min(20, cards.count)))
        }
    }
}

// MARK: - Session

/// A focused spaced-repetition review session over a pre-resolved set of cards.
/// Works entirely offline.
struct StudySessionView: View {
    let title: String
    let cards: [Flashcard]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    @State private var queue: [Flashcard] = []
    @State private var index = 0
    @State private var revealed = false
    @State private var reviewedCount = 0
    @State private var startCount = 0
    @AppStorage("study.answerIn") private var answerIn: AnswerSide = .english
    @AppStorage("study.typeAnswers") private var typeAnswers = false
    @AppStorage("study.autoSpeak") private var autoSpeak = false
    @AppStorage(HanjaMode.key) private var hanjaMode = false
    @State private var typed = ""
    @State private var typedResult: AnswerChecker.Result?
    @State private var openCharacter: HanjaRoute?
    @State private var editingCard: Flashcard?
    @FocusState private var typingFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            SessionTopBar(title: title,
                          subtitle: "\(reviewedCount) reviewed · \(max(0, queue.count - index)) left") {
                if let card = currentCard, card.deck != nil {
                    Button { editingCard = card } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Edit this card")
                    .accessibilityLabel("Edit this card")
                }
                if let card = currentCard {
                    Button {
                        card.isStarred.toggle()
                        try? context.save()
                    } label: {
                        Image(systemName: card.isStarred ? "star.fill" : "star")
                            .foregroundStyle(card.isStarred ? Theme.warning : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(card.isStarred ? "Unstar this card" : "Star this card")
                }
                Menu {
                    Picker("Answer in", selection: $answerIn) {
                        ForEach(AnswerSide.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Type my answers", isOn: $typeAnswers)
                    Toggle("Speak Korean automatically", isOn: $autoSpeak)
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .plainMenu()
            }
            Divider()
            if let card = currentCard {
                cardArea(card)
            } else {
                finishedView
            }
        }
        .sheetFrame(width: 620, height: 540)
        .background(PracticeBackground())
        .onAppear(perform: startSession)
        .sheet(item: $openCharacter) { HanjaCharacterSheet(character: $0.character) }
        .sheet(item: $editingCard) { card in
            if let deck = card.deck { CardEditorView(deck: deck, card: card) }
        }
    }

    private var currentCard: Flashcard? {
        guard index < queue.count else { return nil }
        return queue[index]
    }

    /// Whether the learner answers this card in Korean (sees the English).
    /// "Both" alternates pseudo-randomly but stays fixed for a card at a given
    /// position, so the face doesn't flip while it's on screen.
    private func answersInKorean(_ card: Flashcard) -> Bool {
        switch answerIn {
        case .korean: return true
        case .english: return false
        case .both:
            var hasher = Hasher()
            hasher.combine(card.persistentModelID)
            hasher.combine(index)
            return hasher.finalize() & 1 == 0
        }
    }

    private func cardArea(_ card: Flashcard) -> some View {
        VStack(spacing: 0) {
            ProgressView(value: Double(min(reviewedCount, startCount)), total: Double(max(1, startCount)))
                .tint(Theme.accent)
                .padding(.horizontal).padding(.top, 8)
            Spacer(minLength: 12)
            cardFace(card)
                .contentShape(Rectangle())
                .onTapGesture { if !revealed { reveal(card) } }
            Spacer(minLength: 12)
            if revealed {
                VStack(spacing: 0) {
                    if let result = typedResult {
                        verdictRow(result, card: card).padding(.horizontal)
                    }
                    gradeButtons(card)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if typeAnswers {
                typingArea(card)
            } else {
                Button("Show answer") { reveal(card) }
                    .buttonStyle(.primary)
                    .keyboardShortcut(.space, modifiers: [])
                    .padding()
            }
        }
        .onAppear { speakFrontIfNeeded(card) }
        .onChange(of: index) { _, _ in
            if let next = currentCard { speakFrontIfNeeded(next) }
        }
    }

    private func cardFace(_ card: Flashcard) -> some View {
        let koreanFront = !answersInKorean(card)
        let front = koreanFront ? card.korean : card.english
        let back = koreanFront ? card.english : card.korean
        let koreanVisible = koreanFront || revealed
        return VStack(spacing: 18) {
            Text(front)
                .font(.system(size: 36, weight: .semibold, design: .rounded))
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.5)
            if koreanFront && !card.reading.isEmpty && revealed {
                Text(card.reading).font(.title3).foregroundStyle(.secondary)
            }
            if revealed {
                Divider().frame(width: 120)
                Text(back)
                    .font(.title2)
                    .foregroundStyle(Theme.accent)
                    .multilineTextAlignment(.center)
                // Hanja only after the reveal: on the front it would give the
                // answer away (or stand in for recalling it).
                if hanjaMode, !card.hanja.isEmpty {
                    HanjaLine(hanja: card.hanja) { openCharacter = HanjaRoute(character: $0) }
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !card.example.isEmpty {
                    Text(card.example)
                        .font(.callout).italic()
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)
                }
                if !card.notes.isEmpty {
                    Text(card.notes).font(.caption).foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
            }
            if koreanVisible {
                SpeakButton(text: card.korean, size: .title3)
            }
        }
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity)
        .cardSurface(padding: 24)
        .padding(.horizontal, 20)
    }

    /// Type-the-answer mode: the field and its buttons, shown before reveal.
    private func typingArea(_ card: Flashcard) -> some View {
        let korean = answersInKorean(card)
        return VStack(spacing: 10) {
            TextField(korean ? "Type the Korean…" : "Type the English…", text: $typed)
                .softField()
                .answerInput()
                .focused($typingFocused)
                .onSubmit { checkTyped(card) }
            HStack {
                Button("I don't know") { reveal(card) }
                    .buttonStyle(.borderless)
                Spacer()
                Button("Check") { checkTyped(card) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(Theme.accent)
                    .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding()
        .task(id: index) {
            // Focusing during the card's own appearance animation is dropped.
            try? await Task.sleep(for: .milliseconds(350))
            typingFocused = true
        }
    }

    private func verdictRow(_ result: AnswerChecker.Result, card: Flashcard) -> some View {
        let (icon, color, message): (String, Color, String) = switch result.verdict {
        case .correct: ("checkmark.circle.fill", Theme.success, "Correct!")
        case .close: ("circle.lefthalf.filled", Theme.warning, "Almost — check the spelling")
        case .incorrect: ("xmark.circle.fill", Theme.danger, "Not quite")
        }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(message).font(.subheadline.weight(.semibold)).foregroundStyle(color)
                if result.verdict != .correct {
                    Text("You wrote: \(typed)").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }

    /// The grade a typed answer suggests (highlighted; the learner can still pick another).
    private var suggestedGrade: ReviewGrade? {
        switch typedResult?.verdict {
        case .correct: return .good
        case .close: return .hard
        case .incorrect: return .again
        case nil: return nil
        }
    }

    private func gradeButtons(_ card: Flashcard) -> some View {
        HStack(spacing: 8) {
            ForEach(ReviewGrade.allCases) { grade in
                Button {
                    record(grade, card)
                } label: {
                    VStack(spacing: 3) {
                        Text(grade.label).font(.subheadline.weight(.semibold))
                        Text(SRS.intervalLabel(grade, from: card.srsState))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
                .tint(tint(for: grade))
                .overlay(
                    Capsule().strokeBorder(tint(for: grade), lineWidth: suggestedGrade == grade ? 2 : 0)
                )
                .keyboardShortcut(KeyEquivalent(Character("\(grade.rawValue + 1)")), modifiers: [])
            }
        }
        .padding()
    }

    private func tint(for grade: ReviewGrade) -> Color {
        switch grade {
        case .again: return Theme.danger
        case .hard: return Theme.warning
        case .good: return Theme.accent
        case .easy: return Theme.success
        }
    }

    private var finishedView: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 54))
                .foregroundStyle(Theme.success)
            Text(startCount == 0 ? "Nothing to review" : "Session complete!")
                .font(.system(.title2, design: .rounded).weight(.bold))
            Text(startCount == 0
                 ? "There are no cards in this selection right now."
                 : "You reviewed \(reviewedCount) card\(reviewedCount == 1 ? "" : "s").")
                .foregroundStyle(.secondary)
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Logic

    private func startSession() {
        guard queue.isEmpty, reviewedCount == 0 else { return }
        queue = cards
        startCount = cards.count
        index = 0
        revealed = false
    }

    private func reveal(_ card: Flashcard) {
        typingFocused = false
        withAnimation(.easeOut(duration: 0.15)) { revealed = true }
        // Answering in Korean: the Korean only becomes visible now.
        if autoSpeak, answersInKorean(card) { Speaker.shared.speak(card.korean) }
    }

    private func checkTyped(_ card: Flashcard) {
        guard !revealed, !typed.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let korean = answersInKorean(card)
        typedResult = AnswerChecker.check(typed, accepted: [korean ? card.korean : card.english],
                                          language: korean ? .korean : .english)
        if typedResult?.verdict == .correct { Haptics.success() }
        reveal(card)
    }

    private func speakFrontIfNeeded(_ card: Flashcard) {
        if autoSpeak, !answersInKorean(card) { Speaker.shared.speak(card.korean) }
    }

    private func record(_ grade: ReviewGrade, _ card: Flashcard) {
        card.review(grade)
        StudyActivity.record(.cardReview, in: context)
        reviewedCount += 1
        if grade == .again {
            // Re-show lapsed cards later in the same session.
            queue.append(card)
            Haptics.failure()
        } else {
            Haptics.tap()
        }
        withAnimation(.easeInOut(duration: 0.15)) {
            index += 1
            revealed = false
        }
        typed = ""
        typedResult = nil
    }
}
